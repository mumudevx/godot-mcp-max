import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";

interface Setting {
  value: unknown;
  type: string;
  default?: unknown;
  changed: boolean;
}

interface SetResult {
  name: string;
  old_value: unknown;
  old_type: string;
  value: unknown;
  type: string;
  default?: unknown;
  changed: boolean;
  saved: boolean;
  restart_required: boolean;
  unchanged?: boolean;
  removed?: boolean;
}

interface DialogState {
  visible: boolean;
  advanced: boolean;
  section_listed: boolean;
  property_found: boolean;
  editor?: string;
  widgets?: { numbers: number[]; texts: string[]; checks: boolean[]; colors: string[]; options: string[] };
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

const set = (params: Record<string, unknown>): Promise<SetResult> => session.ok<SetResult>("set_project_setting", params);

async function current(name: string): Promise<Setting | undefined> {
  const result = await session.ok<{ settings: Record<string, Setting> }>("get_project_settings", { keys: [name] });
  return result.settings[name];
}

/** The raw text of a setting's line in project.godot on disk, or undefined. */
function fileValue(name: string): string | undefined {
  const slash = name.indexOf("/");
  const section = name.slice(0, slash);
  const key = name.slice(slash + 1);
  let inSection = false;
  for (const line of session.projectFile().split("\n")) {
    const header = /^\[(.+)\]$/.exec(line);
    if (header) {
      inSection = header[1] === section;
      continue;
    }
    if (inSection && line.startsWith(`${key}=`)) return line.slice(key.length + 1);
  }
  return undefined;
}

/** Sets a value and checks the result, get_project_settings and the file on disk. */
async function setAndCheck(name: string, value: unknown, expected: Partial<SetResult>, fileText: string | undefined): Promise<SetResult> {
  const result = await set({ name, value });
  expect(result).toMatchObject({ name, saved: true, ...expected });
  expect(result.unchanged).toBeUndefined();
  const after = await current(name);
  expect(after?.value).toEqual(result.value);
  expect(after?.type).toBe(result.type);
  expect(after?.changed).toBe(result.changed);
  expect(fileValue(name), name).toBe(fileText);
  return result;
}

/** Values the fresh editor must read back at the end. */
const persisted: Record<string, unknown> = {};
const gone: string[] = [];

describe("set_project_setting: typed settings", () => {
  it("bool", async () => {
    const r = await setAndCheck(
      "display/window/size/resizable",
      false,
      { old_value: true, old_type: "bool", value: false, type: "bool", default: true, changed: true, restart_required: false },
      "false",
    );
    expect(Object.keys(r).sort()).toEqual(["changed", "default", "name", "old_type", "old_value", "restart_required", "saved", "type", "value"]);
    await setAndCheck("display/window/size/resizable", "true", { old_value: false, value: true, changed: false }, undefined);
    await setAndCheck("display/window/size/resizable", false, { value: false, changed: true }, "false");
    persisted["display/window/size/resizable"] = false;
  });

  it("int, from a number or a string of digits", async () => {
    await setAndCheck(
      "display/window/size/viewport_width",
      1600,
      { old_value: 1280, old_type: "int", value: 1600, type: "int", default: 1152, changed: true, restart_required: false },
      "1600",
    );
    await setAndCheck("display/window/size/viewport_width", "1700", { old_value: 1600, value: 1700 }, "1700");
    persisted["display/window/size/viewport_width"] = 1700;
  });

  it("float", async () => {
    await setAndCheck(
      "physics/common/physics_jitter_fix",
      0.25,
      { old_value: 0.5, old_type: "float", value: 0.25, type: "float", default: 0.5, changed: true, restart_required: false },
      "0.25",
    );
    await setAndCheck("physics/common/physics_jitter_fix", 2, { value: 2, type: "float" }, "2.0");
    persisted["physics/common/physics_jitter_fix"] = 2;
  });

  it("String", async () => {
    await setAndCheck(
      "application/config/name",
      "Renamed Fixture",
      { old_value: "MCP Max Fixture", old_type: "String", value: "Renamed Fixture", type: "String", default: "", changed: true },
      '"Renamed Fixture"',
    );
    persisted["application/config/name"] = "Renamed Fixture";
    expect(await session.ok("get_project_info")).toMatchObject({ name: "Renamed Fixture" });
  });

  it("Vector2i, from a constructor string, an array or an object", async () => {
    await setAndCheck(
      "display/window/size/initial_position",
      "Vector2i(100, 200)",
      { old_value: "Vector2i(0, 0)", old_type: "Vector2i", value: "Vector2i(100, 200)", type: "Vector2i", default: "Vector2i(0, 0)", changed: true },
      "Vector2i(100, 200)",
    );
    await setAndCheck("display/window/size/initial_position", [300, 400], { value: "Vector2i(300, 400)" }, "Vector2i(300, 400)");
    await setAndCheck("display/window/size/initial_position", { x: -5, y: 6 }, { value: "Vector2i(-5, 6)" }, "Vector2i(-5, 6)");
    persisted["display/window/size/initial_position"] = "Vector2i(-5, 6)";
  });

  it("Color, from hex, a name or an array", async () => {
    await setAndCheck(
      "rendering/environment/defaults/default_clear_color",
      "#ff8000",
      { old_value: "Color(0.1, 0.2, 0.3, 1)", old_type: "Color", value: "Color(1, 0.5019608, 0, 1)", type: "Color", default: "Color(0.3, 0.3, 0.3, 1)" },
      "Color(1, 0.5019608, 0, 1)",
    );
    await setAndCheck("rendering/environment/defaults/default_clear_color", "cornflower_blue", { value: "Color(0.39215687, 0.58431375, 0.92941177, 1)" }, "Color(0.39215687, 0.58431375, 0.92941177, 1)");
    await setAndCheck("rendering/environment/defaults/default_clear_color", [0, 0.5, 1], { value: "Color(0, 0.5, 1, 1)" }, "Color(0, 0.5, 1, 1)");
    persisted["rendering/environment/defaults/default_clear_color"] = "Color(0, 0.5, 1, 1)";
  });

  it("an int enum setting by name (case-insensitive) and by number", async () => {
    await setAndCheck(
      "display/window/size/mode",
      "maximized",
      { old_value: 0, old_type: "int", value: 2, type: "int", default: 0, changed: true },
      "2",
    );
    await setAndCheck("display/window/size/mode", "Exclusive Fullscreen", { value: 4 }, "4");
    await setAndCheck("display/window/size/mode", 3, { old_value: 4, value: 3 }, "3");
    const err = await session.fail("set_project_setting", { name: "display/window/size/mode", value: "Huge" });
    expect(err.code).toBe("invalid_params");
    expect(err.message).toBe("The value for the setting display/window/size/mode is not a valid int (enum: Windowed (0), Minimized (1), Maximized (2), Fullscreen (3), Exclusive Fullscreen (4)).");
    expect(err.hint).toContain('value: expected int (enum: Windowed (0), Minimized (1), Maximized (2), Fullscreen (3), Exclusive Fullscreen (4)), got the string "Huge".');
    expect((await session.fail("set_project_setting", { name: "display/window/size/mode", value: 9 })).hint).toContain("9 is not one of the enum values");
    persisted["display/window/size/mode"] = 3;
  });

  it("a String enum setting by name returns the option's spelling", async () => {
    await setAndCheck(
      "display/window/stretch/aspect",
      "KEEP_WIDTH",
      { old_value: "expand", old_type: "String", value: "keep_width", type: "String", default: "keep" },
      '"keep_width"',
    );
    const err = await session.fail("set_project_setting", { name: "display/window/stretch/aspect", value: "wide" });
    expect(err.hint).toMatch(/expected String \(one of: ignore, keep, keep_width, keep_height, expand\), got the string "wide"/);
    persisted["display/window/stretch/aspect"] = "keep_width";
  });

  it("PackedStringArray", async () => {
    const name = "editor/script/search_in_file_extensions";
    const before = await current(name);
    expect(before?.type).toBe("PackedStringArray");
    await setAndCheck(
      name,
      ["gd", "gdshader", "txt"],
      { old_value: before?.value, old_type: "PackedStringArray", value: ["gd", "gdshader", "txt"], type: "PackedStringArray", default: before?.default, changed: true },
      'PackedStringArray("gd", "gdshader", "txt")',
    );
    const err = await session.fail("set_project_setting", { name, value: ["gd", 3] });
    expect(err.hint).toMatch(/^value\[1\]: expected String, got the number 3/);
    expect((await session.fail("set_project_setting", { name, value: "gd" })).hint).toMatch(/expected PackedStringArray, got the string "gd"/);
    persisted[name] = ["gd", "gdshader", "txt"];
  });

  it("reports restart_required for settings Godot only applies after a restart", async () => {
    await setAndCheck(
      "audio/general/2d_panning_strength",
      0.75,
      { old_value: 0.5, value: 0.75, type: "float", default: 0.5, restart_required: true, changed: true },
      "0.75",
    );
    persisted["audio/general/2d_panning_strength"] = 0.75;
  });

  it("refuses values of the wrong type with the parser's message as the hint", async () => {
    const err = await session.fail("set_project_setting", { name: "display/window/size/viewport_width", value: "wide" });
    expect(err).toEqual({
      code: "invalid_params",
      message: "The value for the setting display/window/size/viewport_width is not a valid int.",
      hint: 'value: expected int, got the string "wide". The string is not a whole number. Example: 3',
      data: { path: "value", expected: "int" },
    });
    expect((await session.fail("set_project_setting", { name: "display/window/size/viewport_width", value: 1.5 })).hint).toContain("whole number");
    expect((await session.fail("set_project_setting", { name: "rendering/environment/defaults/default_clear_color", value: "notacolor" })).hint).toContain("not a hex colour");
    expect((await session.fail("set_project_setting", { name: "fixture/custom/answer", value: "forty-two" })).hint).toContain("expected int");
    expect(fileValue("display/window/size/viewport_width")).toBe("1700");
  });
});

describe("set_project_setting: custom settings, reset and unchanged values", () => {
  it("creates a custom setting with untyped parsing", async () => {
    const r = await setAndCheck(
      "my_game/difficulty/spawn_area",
      "Vector2(1.5, 2)",
      { old_value: null, old_type: "Nil", value: "Vector2(1.5, 2)", type: "Vector2", changed: true, restart_required: false },
      "Vector2(1.5, 2)",
    );
    expect(r.default).toBeUndefined();
    await setAndCheck("my_game/title", "Hello", { old_value: null, value: "Hello", type: "String" }, '"Hello"');
    await setAndCheck("my_game/count", 5, { value: 5, type: "int" }, "5");
    await setAndCheck("my_game/literal", { $string: "Vector2(1, 2)" }, { value: "Vector2(1, 2)", type: "String" }, '"Vector2(1, 2)"');
    await setAndCheck("my_game/list", [1, "two", "Color(1, 0, 0, 1)"], { value: [1, "two", "Color(1, 0, 0, 1)"], type: "Array" }, '[1, "two", Color(1, 0, 0, 1)]');
    // A custom setting keeps its type once it exists.
    expect((await session.fail("set_project_setting", { name: "my_game/count", value: "many" })).hint).toContain("expected int");
    persisted["my_game/difficulty/spawn_area"] = "Vector2(1.5, 2)";
    persisted["my_game/title"] = "Hello";
    persisted["my_game/count"] = 5;
    persisted["my_game/literal"] = "Vector2(1, 2)";
  });

  it("reset restores the engine default and removes the entry from project.godot", async () => {
    expect(fileValue("display/window/size/viewport_height")).toBe("720");
    const r = await set({ name: "display/window/size/viewport_height", reset: true });
    expect(r).toEqual({
      name: "display/window/size/viewport_height",
      old_value: 720,
      old_type: "int",
      value: 648,
      type: "int",
      default: 648,
      changed: false,
      saved: true,
      restart_required: false,
    });
    expect(fileValue("display/window/size/viewport_height")).toBeUndefined();
    expect(await current("display/window/size/viewport_height")).toEqual({ value: 648, type: "int", default: 648, changed: false });
    persisted["display/window/size/viewport_height"] = 648;
  });

  it("reset on a custom setting deletes it", async () => {
    const r = await set({ name: "fixture/custom/answer", reset: true });
    expect(r).toEqual({
      name: "fixture/custom/answer",
      old_value: 42,
      old_type: "int",
      value: null,
      type: "Nil",
      changed: false,
      saved: true,
      restart_required: false,
      removed: true,
    });
    expect(fileValue("fixture/custom/answer")).toBeUndefined();
    expect(session.projectFile()).not.toContain("[fixture]");
    expect(await current("fixture/custom/answer")).toBeUndefined();
    gone.push("fixture/custom/answer");
    const missing = await session.fail("set_project_setting", { name: "fixture/custom/answer", reset: true });
    expect(missing.code).toBe("not_found");
    expect(missing.data).toEqual({ name: "fixture/custom/answer" });
  });

  it("a value equal to the current one succeeds with unchanged: true and does not rewrite the file", async () => {
    const file = path.join(session.projectDir, "project.godot");
    const before = fs.readFileSync(file, "utf8");
    const mtime = fs.statSync(file).mtimeMs;
    await new Promise((r) => setTimeout(r, 1_100));
    const r = await set({ name: "display/window/size/viewport_width", value: 1700 });
    expect(r).toEqual({
      name: "display/window/size/viewport_width",
      old_value: 1700,
      old_type: "int",
      value: 1700,
      type: "int",
      default: 1152,
      changed: true,
      saved: true,
      restart_required: false,
      unchanged: true,
    });
    expect((await set({ name: "my_game/title", value: "Hello" })).unchanged).toBe(true);
    expect((await set({ name: "display/window/size/viewport_height", reset: true })).unchanged).toBe(true);
    expect(fs.readFileSync(file, "utf8")).toBe(before);
    expect(fs.statSync(file).mtimeMs).toBe(mtime);
  });

  it("reset of a setting stored with its default value still removes the entry", async () => {
    // The fixture stores rendering_method with the default value; an earlier save may already have dropped it.
    const r = await set({ name: "rendering/renderer/rendering_method", reset: true });
    expect(r).toMatchObject({ value: "forward_plus", default: "forward_plus", changed: false, restart_required: true });
    expect(fileValue("rendering/renderer/rendering_method")).toBeUndefined();
  });
});

describe("set_project_setting: refusals", () => {
  it("autoload/* and editor_plugins/* are refused with a hint naming the right tool or reason", async () => {
    const autoload = await session.fail("set_project_setting", { name: "autoload/Game", value: "*res://game.gd" });
    expect(autoload.code).toBe("invalid_params");
    expect(autoload.hint).toMatch(/Use add_autoload and remove_autoload/);
    const plugins = await session.fail("set_project_setting", { name: "editor_plugins/enabled", value: [] });
    expect(plugins.code).toBe("invalid_params");
    expect(plugins.hint).toMatch(/Project Settings > Plugins/);
    expect(fileValue("autoload/Game")).toBe('"*res://game.gd"');
  });

  it("names that are not section/key paths are refused", async () => {
    for (const name of ["nosection", "a//b", "/a/b", "a/b/", "a b/c", "a/b=c", "a/[b]", "a/\"b\"", " "]) {
      const err = await session.fail("set_project_setting", { name, value: 1 });
      expect(err.code, name).toBe("invalid_params");
      if (name.trim()) expect(err.hint, name).toMatch(/Setting names are paths of at least two parts/);
    }
  });

  it("exactly one of value and reset: true must be given", async () => {
    for (const params of [
      { name: "my_game/title" },
      { name: "my_game/title", reset: false },
      { name: "my_game/title", value: null },
      { name: "my_game/title", value: "x", reset: true },
    ]) {
      const err = await session.fail("set_project_setting", params);
      expect(err.code, JSON.stringify(params)).toBe("invalid_params");
      expect(err.message).toBe("Pass exactly one of value and reset: true.");
    }
    expect((await session.fail("set_project_setting", { name: 3, value: 1 })).code).toBe("invalid_params");
    expect((await session.fail("set_project_setting", { name: "a/b", value: 1, reset: "yes" })).code).toBe("invalid_params");
  });
});

describe("set_project_setting: the editor sees the change without a restart", () => {
  const dialog = (params: Record<string, unknown>): Promise<DialogState> => session.ok<DialogState>("internal.settings_dialog", params);

  it("an open Project Settings dialog shows a changed value", async () => {
    const before = await dialog({ name: "display/window/size/viewport_width", open: true });
    expect(before).toMatchObject({ visible: true, advanced: true, section_listed: true, property_found: true, editor: "EditorPropertyInteger" });
    expect(before.widgets?.numbers).toEqual([1700]);
    await set({ name: "display/window/size/viewport_width", value: 1800 });
    const after = await dialog({ name: "display/window/size/viewport_width" });
    expect(after.widgets?.numbers).toEqual([1800]);
    persisted["display/window/size/viewport_width"] = 1800;
  });

  it("an open dialog lists a new custom setting and its value", async () => {
    expect(await dialog({ name: "my_game/dialog/probe" })).toMatchObject({ visible: true, section_listed: false });
    await set({ name: "my_game/dialog/probe", value: 7 });
    const state = await dialog({ name: "my_game/dialog/probe" });
    expect(state).toMatchObject({ visible: true, section_listed: true, property_found: true, editor: "EditorPropertyInteger" });
    expect(state.widgets?.numbers).toEqual([7]);
    persisted["my_game/dialog/probe"] = 7;
  });

  it("other editor types show the new value: Vector2i, Color, enum, String", async () => {
    const position = await dialog({ name: "display/window/size/initial_position" });
    expect(position.widgets?.numbers).toEqual([-5, 6]);
    await set({ name: "display/window/size/initial_position", value: [11, 12] });
    expect((await dialog({ name: "display/window/size/initial_position" })).widgets?.numbers).toEqual([11, 12]);
    persisted["display/window/size/initial_position"] = "Vector2i(11, 12)";

    await set({ name: "rendering/environment/defaults/default_clear_color", value: "#00ff00" });
    expect((await dialog({ name: "rendering/environment/defaults/default_clear_color" })).widgets?.colors).toEqual(["Color(0, 1, 0, 1)"]);
    persisted["rendering/environment/defaults/default_clear_color"] = "Color(0, 1, 0, 1)";

    await set({ name: "display/window/size/mode", value: "Windowed" });
    expect((await dialog({ name: "display/window/size/mode" })).widgets?.options).toEqual(["Windowed"]);
    persisted["display/window/size/mode"] = 0;

    await set({ name: "application/config/name", value: "Shown In Dialog" });
    const name = await dialog({ name: "application/config/name", close: true });
    expect(name.widgets?.texts).toContain("Shown In Dialog");
    persisted["application/config/name"] = "Shown In Dialog";
  });

  it("a dialog opened after the change shows the new value", async () => {
    await set({ name: "physics/common/physics_jitter_fix", value: 0.125 });
    const state = await dialog({ name: "physics/common/physics_jitter_fix", open: true, close: true });
    expect(state).toMatchObject({ visible: true, property_found: true });
    expect(state.widgets?.numbers).toEqual([0.125]);
    persisted["physics/common/physics_jitter_fix"] = 0.125;
  });
});

describe("set_project_setting: a fresh editor reads the same values", () => {
  it("after a restart on the same project", async () => {
    await session.restart();
    const names = Object.keys(persisted);
    const result = await session.ok<{ settings: Record<string, Setting>; missing?: string[] }>("get_project_settings", { keys: [...names, ...gone] });
    for (const name of names) expect(result.settings[name]?.value, name).toEqual(persisted[name]);
    expect(result.missing).toEqual(gone);
    expect(await session.ok("get_project_info")).toMatchObject({ name: "Shown In Dialog" });
  });
});
