import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import { COMMON_INC, FLAT, SHADED, fileBytes, filePath, fileText, res, startResourceSession } from "../helpers/resource-tools.js";
import { revisionOf } from "../helpers/script-tools.js";
import { ALL_UNIFORMS, BROKEN_SHADERS, SHADER_GLOBALS, type CheckFields, type ShaderParams, type Uniform } from "../helpers/shader-tools.js";

interface Created extends CheckFields {
  path: string;
  uid: string;
  created: boolean;
  overwritten: boolean;
  template?: string;
  revision: string;
}

interface Read extends CheckFields {
  path: string;
  content: string;
  start_line: number;
  end_line: number;
  total_lines: number;
  truncated: boolean;
  revision: string;
  includes: Array<{ include: string; path: string; line: number; exists: boolean }>;
}

interface Edited extends CheckFields {
  path: string;
  changes: number;
  lines_before: number;
  lines_after: number;
  revision: string;
  unchanged?: boolean;
  loaded_shader_updated: boolean;
}

const TEMPLATES: Record<string, string[]> = {
  spatial: ["blank", "unshaded", "basic_lit", "rim_light", "dissolve", "vertex_wave"],
  canvas_item: ["blank", "unshaded", "basic_lit", "outline", "flash", "scroll"],
  particles: ["blank", "basic", "orbit"],
  sky: ["blank", "gradient", "sun_disk"],
  fog: ["blank", "uniform_density", "height_falloff"],
};

const BAD_INCLUDE = "float broken() {\n\treturn 1.0;\n\treturn undefined_thing;\n}\n";

describe("shader files", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession({
      mutate: (dir) => {
        fs.appendFileSync(path.join(dir, "project.godot"), SHADER_GLOBALS);
        fs.writeFileSync(path.join(dir, "resource_fixture", "bad.gdshaderinc"), BAD_INCLUDE);
      },
    });
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("creates a shader from every template, and every template compiles", async () => {
    for (const [type, names] of Object.entries(TEMPLATES)) {
      for (const name of names) {
        const file = res(`templates/${type}_${name}.gdshader`);
        const created = await session.ok<Created>("create_shader", { path: file, shader_type: type, template: name });
        expect(created, `${type}/${name}: ${JSON.stringify(created.errors)}`).toMatchObject({ path: file, created: true, overwritten: false, template: name, shader_type: type, valid: true, checked: true, errors: [] });
        expect(created.uid, `${type}/${name} has a UID`).toMatch(/^uid:\/\//);
        expect(created.revision).toBe(revisionOf(fileBytes(session, file)));
        if (name !== "blank") expect(created.uniforms.length, `${type}/${name} exposes uniforms`).toBeGreaterThan(0);
      }
    }
    const defaults = await session.ok<Created>("create_shader", { path: res("templates/default.gdshader") });
    expect(defaults).toMatchObject({ shader_type: "spatial", template: "blank", valid: true });
    const unshaded = await session.ok<Created>("create_shader", { path: res("templates/unshaded.gdshader"), template: "unshaded" });
    expect(unshaded.uniforms).toEqual([{ name: "color", type: "vec4", value_type: "Color", hint: "source_color", default: "Color(1, 1, 1, 1)", line: 4 }]);
  });

  it("writes content as given and reports compile errors without refusing the write", async () => {
    const text = "shader_type canvas_item;\r\n\r\nvoid fragment() {\r\n\tCOLOR = vec4(1.0)\r\n}";
    const created = await session.ok<Created>("create_shader", { path: res("made/crlf.gdshader"), content: text });
    expect(fileText(session, res("made/crlf.gdshader"))).toBe(text);
    expect(created).toMatchObject({ valid: false, checked: true, shader_type: "canvas_item" });
    expect(created.errors).toEqual([{ line: 5, message: "Expected a ';'." }]);
    const include = await session.ok<Created>("create_shader", { path: res("made/helpers.gdshaderinc"), content: "uniform float amount = 2.0;\n" });
    expect(include).toMatchObject({ valid: null, checked: false, shader_type: null });
    expect(include.uniforms).toMatchObject([{ name: "amount", default: 2 }]);
  });

  it("reports the line and message of every broken shader in the table", async () => {
    expect(BROKEN_SHADERS.length).toBeGreaterThanOrEqual(12);
    let i = 0;
    for (const broken of BROKEN_SHADERS) {
      const created = await session.ok<Created>("create_shader", { path: res(`broken/case_${i++}.gdshader`), content: broken.code });
      expect(created.valid, broken.name).toBe(false);
      expect(created.checked, broken.name).toBe(true);
      expect(created.errors.length, `${broken.name}: ${JSON.stringify(created.errors)}`).toBeGreaterThan(0);
      const first = created.errors[0];
      expect(first?.line, `${broken.name}: ${JSON.stringify(created.errors)}`).toBe(broken.line);
      expect(first?.message, broken.name).toContain(broken.message);
      expect(created.uniforms.every((u) => typeof u.name === "string"), broken.name).toBe(true);
    }
    const errors = await session.ok<{ errors: unknown[] }>("get_editor_errors");
    expect(errors.errors, "checks keep compile errors out of the editor log").toEqual([]);
  });

  it("reports errors inside included files with the include's file and line", async () => {
    const created = await session.ok<Created>("create_shader", {
      path: res("made/uses_bad.gdshader"),
      content: 'shader_type spatial;\n#include "../bad.gdshaderinc"\nvoid fragment() {\n}\n',
    });
    expect(created.valid).toBe(false);
    expect(created.errors).toEqual([{ file: res("bad.gdshaderinc"), line: 3, include_line: 2, message: "Unknown identifier in expression: 'undefined_thing'." }]);
    const good = await session.ok<Created>("create_shader", {
      path: res("made/uses_common.gdshader"),
      content: 'shader_type spatial;\n#include "../common.gdshaderinc"\nuniform float own = 1.0;\nvoid fragment() {\n\tALBEDO = vec3(half_of(inc_amount) * own);\n}\n',
    });
    expect(good.valid).toBe(true);
    expect(good.uniforms).toEqual([
      { name: "inc_amount", type: "float", value_type: "float", default: 0.25, line: 1, file: COMMON_INC },
      { name: "own", type: "float", value_type: "float", default: 1, line: 3 },
    ]);
    const read = await session.ok<Read>("read_shader", { path: res("made/uses_common.gdshader") });
    expect(read.includes).toEqual([{ include: "../common.gdshaderinc", path: COMMON_INC, line: 2, exists: true }]);
  });

  it("lists uniforms of every type and hint, with groups, arrays, instance and global uniforms", async () => {
    const created = await session.ok<Created>("create_shader", { path: res("made/all_uniforms.gdshader"), content: ALL_UNIFORMS });
    expect(created.valid, JSON.stringify(created.errors)).toBe(true);
    const byName = Object.fromEntries(created.uniforms.map((u) => [u.name, u])) as Record<string, Uniform>;
    const pick = (name: string): Omit<Uniform, "line"> => {
      const { line: _line, ...rest } = byName[name] as Uniform;
      return rest;
    };
    expect(created.uniforms.map((u) => u.name)).toEqual([
      "f_plain", "f_range", "i_val", "i_enum", "u_val", "b_val", "v2", "v3", "v4", "c3", "c4", "iv2", "iv3", "iv4", "uv2", "bv3",
      "m2", "m3", "m4", "tex", "normal_tex", "tex_array", "tex_3d", "cube", "screen", "rough", "detail", "floats", "colors",
      "tint_instance", "world_tint",
    ]);
    expect(pick("f_plain")).toEqual({ name: "f_plain", type: "float", value_type: "float", default: null });
    expect(pick("f_range")).toEqual({ name: "f_range", type: "float", value_type: "float", hint: "hint_range(0.0, 1.0, 0.1)", default: 0.5 });
    expect(pick("i_val")).toMatchObject({ value_type: "int", default: -3 });
    expect(pick("i_enum")).toMatchObject({ value_type: "int", hint: 'hint_enum("One", "Two", "Three")', default: 1 });
    expect(pick("u_val")).toMatchObject({ type: "uint", value_type: "int", default: 7 });
    expect(pick("b_val")).toMatchObject({ value_type: "bool", default: true });
    expect(pick("v2")).toMatchObject({ value_type: "Vector2", default: "Vector2(1, 2)" });
    expect(pick("v3")).toMatchObject({ value_type: "Vector3", default: "Vector3(1, 2, 3)" });
    expect(pick("v4")).toMatchObject({ value_type: "Vector4", default: "Vector4(1, 2, 3, 4)" });
    expect(pick("c3")).toMatchObject({ value_type: "Color", hint: "source_color", default: "Color(1, 0.5, 0, 1)" });
    expect(pick("c4")).toMatchObject({ value_type: "Color", default: "Color(0, 0, 1, 0.5)" });
    expect(pick("iv2")).toMatchObject({ value_type: "Vector2i", default: "Vector2i(1, 2)" });
    expect(pick("iv3")).toMatchObject({ value_type: "Vector3i", default: "Vector3i(1, 2, 3)" });
    expect(pick("iv4")).toMatchObject({ value_type: "Vector4i", default: "Vector4i(1, 2, 3, 4)" });
    expect(pick("uv2")).toMatchObject({ type: "uvec2", value_type: "Vector2i", default: "Vector2i(1, 2)" });
    expect(pick("bv3")).toMatchObject({ type: "bvec3", value_type: "int", default: 5 });
    expect(pick("m2")).toMatchObject({ value_type: "Transform2D", default: "Transform2D(1, 0, 0, 2, 0, 0)" });
    expect(pick("m3")).toMatchObject({ value_type: "Basis" });
    expect(pick("m4")).toMatchObject({ value_type: "Projection" });
    expect(pick("tex")).toMatchObject({ value_type: "Texture2D", hint: "source_color, filter_nearest", default: null });
    expect(pick("normal_tex")).toMatchObject({ value_type: "Texture2D", hint: "hint_normal" });
    expect(pick("tex_array")).toMatchObject({ value_type: "TextureLayered" });
    expect(pick("tex_3d")).toMatchObject({ value_type: "Texture3D" });
    expect(pick("cube")).toMatchObject({ value_type: "TextureLayered" });
    expect(pick("screen")).toMatchObject({ hint: "hint_screen_texture" });
    expect(pick("rough")).toMatchObject({ group: "Surface", default: 0.3 });
    expect(pick("detail")).toMatchObject({ group: "Surface/Detail", default: 0.1 });
    expect(pick("floats")).toMatchObject({ value_type: "PackedFloat32Array", array_size: 3 });
    expect(pick("colors")).toMatchObject({ value_type: "PackedColorArray", array_size: 2, hint: "source_color" });
    expect(pick("tint_instance")).toMatchObject({ instance: true, value_type: "Color", default: "Color(1, 1, 1, 1)" });
    expect(pick("world_tint")).toMatchObject({ global: true, type: "vec4" });
    expect(byName.f_plain?.line).toBe(3);
    expect(byName.world_tint?.line).toBe(36);
  });

  it("reads a shader like read_script, with includes and the check", async () => {
    const read = await session.ok<Read>("read_shader", { path: FLAT });
    expect(read).toMatchObject({ path: FLAT, start_line: 1, end_line: 9, total_lines: 9, truncated: false, includes: [], shader_type: "spatial", valid: true });
    expect(read.content).toBe(fileText(session, FLAT));
    expect(read.revision).toBe(revisionOf(fileBytes(session, FLAT)));
    expect(read.uniforms.map((u) => u.name)).toEqual(["color", "strength"]);
    const part = await session.ok<Read>("read_shader", { path: FLAT, start_line: 4, max_lines: 2 });
    expect(part).toMatchObject({ start_line: 4, end_line: 5, truncated: true });
    expect(part.content).toBe("uniform vec4 color : source_color = vec4(1.0, 0.0, 0.0, 1.0);\nuniform float strength : hint_range(0.0, 1.0) = 1.0;\n");
    const include = await session.ok<Read>("read_shader", { path: COMMON_INC });
    expect(include).toMatchObject({ valid: null, checked: false });
    const missing = await session.ok<Read>("read_shader", { path: res("broken/case_14.gdshader") });
    expect(missing.includes).toEqual([{ include: "res://nope.gdshaderinc", path: "res://nope.gdshaderinc", line: 2, exists: false }]);
    expect((await session.fail("read_shader", { path: FLAT, start_line: 50 })).code).toBe("invalid_params");
  });

  it("refuses bad paths, existing files, mixed arguments and unknown templates", async () => {
    const exists = await session.fail("create_shader", { path: FLAT });
    expect(exists.code).toBe("already_exists");
    expect(exists.hint).toContain("edit_shader");
    const before = fileBytes(session, FLAT);
    expect((await session.fail("create_shader", { path: FLAT, content: "x", template: "blank" })).code).toBe("invalid_params");
    expect(fileBytes(session, FLAT)).toEqual(before);
    const type = await session.fail("create_shader", { path: res("n.gdshader"), shader_type: "volume" });
    expect(type.code).toBe("invalid_params");
    const template = await session.fail("create_shader", { path: res("n.gdshader"), shader_type: "sky", template: "outline" });
    expect(template.hint).toContain("gradient");
    expect((template.data as { templates: Record<string, string[]> }).templates.fog).toEqual(TEMPLATES.fog);
    expect((await session.fail("create_shader", { path: res("n.gdshaderinc") })).message).toContain("needs content");
    expect((await session.fail("create_shader", { path: res("n.gd") })).hint).toContain("script");
    expect((await session.fail("create_shader", { path: res("n.shader") })).hint).toContain(".gdshader");
    expect((await session.fail("create_shader", { path: res("n") })).message).toContain("no file extension");
    expect((await session.fail("create_shader", { path: "res://addons/godot_mcp_max/n.gdshader" })).code).toBe("invalid_params");
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("create_shader", { path: `${bad}.gdshader` })).code, bad).toBe("invalid_params");
    expect((await session.fail("read_shader", { path: res("none.gdshader") })).code).toBe("not_found");
    expect((await session.fail("read_shader", { path: res("loot.gd") })).code).toBe("invalid_params");
    expect(fs.existsSync(filePath(session, res("n.gdshader")))).toBe(false);
  });
});

describe("edit_shader", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("edits with replacements, line edits and content, keeping the bytes outside the edit", async () => {
    const file = res("made/edit.gdshader");
    const original = "shader_type spatial;\r\nuniform float a = 1.0;\r\n\r\nvoid fragment() {\r\n\tALBEDO = vec3(a);\r\n}";
    fs.mkdirSync(path.dirname(filePath(session, file)), { recursive: true });
    fs.writeFileSync(filePath(session, file), original);
    const read = await session.ok<Read>("read_shader", { path: file });
    const replaced = await session.ok<Edited>("edit_shader", {
      path: file,
      expected_revision: read.revision,
      replacements: [{ old_text: "uniform float a = 1.0;", new_text: "uniform float a = 2.0;\r\nuniform float b = 0.5;" }],
    });
    expect(replaced).toMatchObject({ changes: 1, lines_before: 6, lines_after: 7, valid: true });
    expect(replaced.uniforms.map((u) => [u.name, u.default])).toEqual([["a", 2], ["b", 0.5]]);
    expect(fileText(session, file)).toBe(original.replace("uniform float a = 1.0;", "uniform float a = 2.0;\r\nuniform float b = 0.5;"));
    const lines = await session.ok<Edited>("edit_shader", { path: file, line_edits: [{ start_line: 6, end_line: 6, text: "\tALBEDO = vec3(a * b);" }] });
    expect(lines.valid).toBe(true);
    expect(fileText(session, file)).toContain("\tALBEDO = vec3(a * b);\r\n}");
    expect(fileText(session, file).endsWith("}")).toBe(true);
    const broken = await session.ok<Edited>("edit_shader", { path: file, replacements: [{ old_text: "vec3(a * b);", new_text: "vec3(a * c);" }] });
    expect(broken).toMatchObject({ valid: false, errors: [{ line: 6, message: "Unknown identifier in expression: 'c'." }] });
    const content = await session.ok<Edited>("edit_shader", { path: file, content: "shader_type canvas_item;\n" });
    expect(content).toMatchObject({ shader_type: "canvas_item", valid: true, uniforms: [] });
    const same = await session.ok<Edited>("edit_shader", { path: file, content: "shader_type canvas_item;\n" });
    expect(same).toMatchObject({ unchanged: true, changes: 0, loaded_shader_updated: false });
  });

  it("refuses stale revisions, unmatched text and bad edit shapes without touching the file", async () => {
    const before = fileBytes(session, FLAT);
    const stale = await session.fail("edit_shader", { path: FLAT, expected_revision: "0000000000000000", content: "x" });
    expect(stale.data).toMatchObject({ current_revision: revisionOf(before) });
    expect((await session.fail("edit_shader", { path: FLAT, replacements: [{ old_text: "nope", new_text: "x" }] })).code).toBe("invalid_params");
    expect((await session.fail("edit_shader", { path: FLAT, line_edits: [{ start_line: 40, end_line: 40, text: "x" }] })).code).toBe("invalid_params");
    expect((await session.fail("edit_shader", { path: FLAT, content: "x", replacements: [{ old_text: "a", new_text: "b" }] })).code).toBe("invalid_params");
    expect((await session.fail("edit_shader", { path: FLAT })).code).toBe("invalid_params");
    expect((await session.fail("edit_shader", { path: res("none.gdshader"), content: "x" })).code).toBe("not_found");
    expect((await session.fail("edit_shader", { path: res("red.tres"), content: "x" })).code).toBe("invalid_params");
    expect(fileBytes(session, FLAT)).toEqual(before);
  });

  it("gives materials in open scenes the new shader at once", async () => {
    await session.ok("open_scene", { path: SHADED });
    const before = await session.ok<ShaderParams>("get_shader_params", { path: "Painted" });
    expect(before.params.map((p) => p.name)).toEqual(["color", "strength"]);
    const edited = await session.ok<Edited>("edit_shader", {
      path: FLAT,
      replacements: [{ old_text: "uniform float strength", new_text: "uniform float glow = 0.75;\nuniform float strength" }],
    });
    expect(edited).toMatchObject({ valid: true, loaded_shader_updated: true });
    const after = await session.ok<ShaderParams>("get_shader_params", { path: "Painted" });
    expect(after.params.map((p) => [p.name, p.value])).toEqual([["color", "Color(1, 0, 0, 1)"], ["glow", 0.75], ["strength", 1]]);
    const errors = await session.ok<{ errors: unknown[] }>("get_editor_errors");
    expect(errors.errors).toEqual([]);
  });
});
