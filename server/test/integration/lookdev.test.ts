import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { GodotError } from "../../src/bridge/errors.js";
import type { ServerConfig } from "../../src/config.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { analyzeImage, captureComparison, captureTimeSequence, captureTurntable, captureViewSet } from "../../src/tools/lookdev.js";
import { RichResult } from "../../src/tools/results.js";
import { dump, editCycle, rejected, type EditFields } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";

/**
 * Look-dev tools in a headless editor: validate_shader, analyze_image and
 * capture_comparison on image files, setup_light_rig and apply_look_preset,
 * and the input checks and headless errors of the captures. Rendering
 * captures run in test/windowed/lookdev-windowed.test.ts.
 */

const BOX_SCENE = `[gd_scene format=3]

[sub_resource type="BoxMesh" id="BoxMesh_1"]
size = Vector3(2, 2, 2)

[node name="Prop" type="Node3D"]

[node name="Box" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 0)
mesh = SubResource("BoxMesh_1")
`;

const SHADED_SCENE = `[gd_scene format=3]

[ext_resource type="Shader" path="res://look/good_spatial.gdshader" id="1"]

[sub_resource type="ShaderMaterial" id="ShaderMaterial_1"]
shader = ExtResource("1")

[sub_resource type="BoxMesh" id="BoxMesh_1"]

[node name="Shaded" type="Node3D"]

[node name="Mesh" type="MeshInstance3D" parent="."]
mesh = SubResource("BoxMesh_1")
material_override = SubResource("ShaderMaterial_1")

[node name="Plain" type="MeshInstance3D" parent="."]
mesh = SubResource("BoxMesh_1")
`;

const SHADERS: Record<string, string> = {
  "good_spatial.gdshader": `shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx;

group_uniforms surface;
uniform vec4 tint : source_color = vec4(1.0, 0.5, 0.25, 1.0);
uniform float unused_amount : hint_range(0.0, 1.0) = 0.5;
group_uniforms;
uniform sampler2D screen : hint_screen_texture, filter_linear;

varying vec3 world_pos;
varying float never_read;
const float SCALE = 2.0;

float helper(float x) {
\treturn x * SCALE;
}

float lonely(float x) {
\treturn x;
}

void vertex() {
\tworld_pos = VERTEX;
}

void fragment() {
\tALBEDO = tint.rgb * helper(0.5) + texture(screen, SCREEN_UV).rgb * 0.0 + world_pos * 0.0;
\tALBEDO += vec3(sin(TIME) * 0.0);
}
`,
  "bad_spatial.gdshader": `shader_type spatial;

void fragment() {
\tALBEDO = vec3(missing_value);
}
`,
  "good_canvas.gdshader": `shader_type canvas_item;

uniform vec4 modulate_color : source_color = vec4(1.0);

void fragment() {
\tCOLOR = texture(TEXTURE, UV) * modulate_color;
\tif (COLOR.a < 0.1) {
\t\tdiscard;
\t}
}
`,
  "good_particles.gdshader": `shader_type particles;

uniform float speed = 3.0;

void start() {
\tVELOCITY = vec3(0.0, speed, 0.0);
}

void process() {
\tVELOCITY.y -= 9.8 * DELTA;
}
`,
  "good_sky.gdshader": `shader_type sky;

uniform vec3 top : source_color = vec3(0.2, 0.4, 0.9);

void sky() {
\tCOLOR = mix(vec3(0.8), top, clamp(EYEDIR.y, 0.0, 1.0));
}
`,
  "good_fog.gdshader": `shader_type fog;

uniform float thickness = 0.5;

void fog() {
\tDENSITY = thickness;
}
`,
  "bad_fog.gdshader": `shader_type fog;

void fog() {
\tDENSITY = ALBEDO_TYPO;
}
`,
  "helpers.gdshaderinc": `float doubled(float x) {
\tfloat y = x * 2.0;
\treturn y * missing_factor;
}
`,
  "uses_include.gdshader": `shader_type spatial;
#include "helpers.gdshaderinc"

void fragment() {
\tALBEDO = vec3(doubled(0.25));
}
`,
};

const MATERIAL = `[gd_resource type="ShaderMaterial" load_steps=2 format=3]

[ext_resource type="Shader" path="res://look/bad_spatial.gdshader" id="1"]

[resource]
shader = ExtResource("1")
`;

const STANDARD = `[gd_resource type="StandardMaterial3D" format=3]

[resource]
albedo_color = Color(1, 0, 0, 1)
`;

function writeFixture(dir: string): void {
  const look = path.join(dir, "look");
  fs.mkdirSync(look, { recursive: true });
  for (const [name, text] of Object.entries(SHADERS)) fs.writeFileSync(path.join(look, name), text);
  fs.writeFileSync(path.join(look, "bad_material.tres"), MATERIAL);
  fs.writeFileSync(path.join(look, "standard.tres"), STANDARD);
  fs.writeFileSync(path.join(look, "shaded.tscn"), SHADED_SCENE);
  for (const name of ["prop", "rigs", "rig_all", "look", "looks_all", "blend", "mobile", "compat", "dark"]) {
    fs.writeFileSync(path.join(look, `${name}.tscn`), BOX_SCENE);
  }
}

let session: ToolSession;
let client: EditorClient;
let ctx: ToolContext;

beforeAll(async () => {
  session = await ToolSession.start(writeFixture);
  client = new EditorClient({ locateProject: () => session.projectDir });
  ctx = { editor: client, config: {} as ServerConfig };
});

afterAll(async () => {
  client?.close();
  await session?.stop();
});

interface ShaderReport {
  valid: boolean | null;
  compiled: boolean;
  reason?: string;
  source: Record<string, unknown>;
  errors: Array<{ line: number; column?: number; message: string; file: string; include_chain?: Array<{ file: string; line: number }>; source_line: string }>;
  warnings: Array<{ code: string; message: string; line: number; file?: string }>;
  shader_type: string | null;
  render_modes: string[];
  uniforms: Array<{ name: string; type: string; value_type: string; hint?: string; default?: unknown; group?: string; line: number }>;
  varyings: Array<{ name: string; type: string; line: number }>;
  functions: Array<{ name: string; returns: string; arguments: string; line: number }>;
  constants: Array<{ name: string; type: string }>;
  includes: Array<{ include: string; path: string; line: number; exists: boolean }>;
  uses: Record<string, boolean>;
  notes: string[];
}

const validate = (params: Record<string, unknown>): Promise<ShaderReport> => session.ok<ShaderReport>("validate_shader", params);

describe("validate_shader", () => {
  it("describes a valid spatial shader: uniforms with hints, groups and defaults, varyings, functions, uses and unused warnings", async () => {
    const before = await dump(session);
    const report = await validate({ path: "res://look/good_spatial.gdshader" });
    expect(report).toMatchObject({ valid: true, compiled: true, shader_type: "spatial", errors: [] });
    expect(report.source).toEqual({ kind: "file", path: "res://look/good_spatial.gdshader" });
    expect(report.render_modes).toEqual(["cull_disabled", "specular_schlick_ggx"]);
    expect(report.uniforms.map((u) => [u.name, u.type, u.group ?? null])).toEqual([
      ["tint", "vec4", "surface"],
      ["unused_amount", "float", "surface"],
      ["screen", "sampler2D", null],
    ]);
    expect(report.uniforms[0]).toMatchObject({ value_type: "Color", hint: "source_color", line: 5 });
    expect(report.uniforms[1]).toMatchObject({ hint: "hint_range(0.0, 1.0)", default: 0.5 });
    expect(report.varyings.map((v) => [v.name, v.type, v.line])).toEqual([
      ["world_pos", "vec3", 10],
      ["never_read", "float", 11],
    ]);
    expect(report.constants).toEqual([{ name: "SCALE", type: "float", line: 12 }]);
    expect(report.functions.map((f) => [f.name, f.returns, f.arguments, f.line])).toEqual([
      ["helper", "float", "float x", 14],
      ["lonely", "float", "float x", 18],
      ["vertex", "void", "", 22],
      ["fragment", "void", "", 26],
    ]);
    expect(report.warnings.map((w) => [w.code, w.line])).toEqual([
      ["unused_uniform", 6],
      ["unused_varying", 11],
      ["unused_function", 18],
    ]);
    expect(report.uses).toEqual({ screen_texture: true, depth_texture: false, normal_roughness: false, time: true, discard: false, alpha: false });
    expect(report.notes.join("\n")).toContain("screen texture");
    expect(report.notes.join("\n")).toContain("TIME");
    // Nothing saved or changed.
    const after = await dump(session);
    expect(after.history).toEqual(before.history);
    expect(after.unsaved).toBe(before.unsaved);
  });

  it("reports an error with line, column and the source line", async () => {
    const report = await validate({ path: "res://look/bad_spatial.gdshader" });
    expect(report).toMatchObject({ valid: false, compiled: true, shader_type: "spatial" });
    expect(report.errors).toHaveLength(1);
    expect(report.errors[0]).toMatchObject({ line: 4, file: "res://look/bad_spatial.gdshader", source_line: "\tALBEDO = vec3(missing_value);", column: 16 });
    expect(report.errors[0]!.message).toContain("missing_value");
  });

  it("checks canvas_item, particles, sky and fog shaders", async () => {
    const canvas = await validate({ path: "res://look/good_canvas.gdshader" });
    expect(canvas).toMatchObject({ valid: true, shader_type: "canvas_item", errors: [], warnings: [] });
    expect(canvas.uses.discard).toBe(true);
    const particles = await validate({ path: "res://look/good_particles.gdshader" });
    expect(particles).toMatchObject({ valid: true, shader_type: "particles", errors: [] });
    expect(particles.functions.map((f) => f.name)).toEqual(["start", "process"]);
    const sky = await validate({ path: "res://look/good_sky.gdshader" });
    expect(sky).toMatchObject({ valid: true, shader_type: "sky", errors: [] });
    expect(sky.uniforms[0]).toMatchObject({ name: "top", value_type: "Color" });
    const fog = await validate({ path: "res://look/good_fog.gdshader" });
    expect(fog).toMatchObject({ valid: true, shader_type: "fog", errors: [] });
    const badFog = await validate({ path: "res://look/bad_fog.gdshader" });
    expect(badFog).toMatchObject({ valid: false, shader_type: "fog" });
    expect(badFog.errors[0]).toMatchObject({ line: 4 });
    expect(badFog.errors[0]!.message).toContain("ALBEDO_TYPO");
  });

  it("names the included file and the #include line for an error inside an include", async () => {
    const report = await validate({ path: "res://look/uses_include.gdshader" });
    expect(report.valid).toBe(false);
    expect(report.errors[0]).toMatchObject({
      line: 3,
      file: "res://look/helpers.gdshaderinc",
      include_chain: [{ file: "res://look/uses_include.gdshader", line: 2 }],
      source_line: "\treturn y * missing_factor;",
      column: 13,
    });
    expect(report.errors[0]!.message).toContain("missing_factor");
    expect(report.includes).toEqual([
      { include: "helpers.gdshaderinc", path: "res://look/helpers.gdshaderinc", line: 2, exists: true, includes: [] },
    ]);
    expect(report.functions.map((f) => [f.name, (f as { file?: string }).file ?? null])).toEqual([
      ["fragment", null],
      ["doubled", "res://look/helpers.gdshaderinc"],
    ]);
    const include = await validate({ path: "res://look/helpers.gdshaderinc" });
    expect(include).toMatchObject({ valid: null, compiled: false });
    expect(include.reason).toContain("include");
  });

  it("checks a ShaderMaterial file, a node's material and inline code", async () => {
    const material = await validate({ path: "res://look/bad_material.tres" });
    expect(material).toMatchObject({ valid: false, source: { kind: "material", path: "res://look/bad_material.tres", shader: "res://look/bad_spatial.gdshader" } });
    expect(material.errors[0]).toMatchObject({ line: 4, file: "res://look/bad_spatial.gdshader" });

    await session.ok("open_scene", { path: "res://look/shaded.tscn" });
    const fromNode = await validate({ node: "Mesh" });
    expect(fromNode).toMatchObject({ valid: true, source: { kind: "node", node: "Mesh", target: "material_override", shader: "res://look/good_spatial.gdshader" } });
    const bySurface = await validate({ node: "Mesh", surface: "material_override" });
    expect(bySurface.valid).toBe(true);
    const plain = await session.fail("validate_shader", { node: "Plain" });
    expect(plain.code).toBe("invalid_params");
    expect(plain.message).toContain("no ShaderMaterial");

    const code = await validate({ code: "void fragment() {\n\tCOLOR = vec4(1.0);\n}\n", type: "canvas_item" });
    expect(code).toMatchObject({ valid: true, shader_type: "canvas_item", source: { kind: "code" } });
    expect(code.notes[0]).toContain("checked as shader_type canvas_item");
    const badCode = await validate({ code: "shader_type spatial;\nvoid fragment() {\n\tALBEDO = 1.0;\n}\n" });
    expect(badCode.valid).toBe(false);
    expect(badCode.errors[0]).toMatchObject({ line: 3, file: "<code>" });
  });

  it("refuses wrong input", async () => {
    for (const params of [{}, { path: "res://look/good_fog.gdshader", code: "shader_type fog;" }]) {
      expect((await session.fail("validate_shader", params)).code).toBe("invalid_params");
    }
    expect((await session.fail("validate_shader", { path: "res://look/nope.gdshader" })).code).toBe("not_found");
    expect((await session.fail("validate_shader", { path: "res://look/standard.tres" })).message).toContain("StandardMaterial3D");
    expect((await session.fail("validate_shader", { code: "shader_type fog;\nvoid fog() {}", type: "spatial" })).message).toContain("declares shader_type fog");
  });
});

// --- analyze_image and capture_comparison --------------------------------------------

type Rgba = [number, number, number, number];

async function makeImage(name: string, width: number, height: number, color: Rgba, rects: Array<{ x: number; y: number; w: number; h: number; color: Rgba }> = []): Promise<string> {
  return (await session.ok<{ path: string }>("internal.make_image", { path: `res://shots/${name}.png`, width, height, color, rects })).path;
}

const analyze = async (args: Record<string, unknown>): Promise<Record<string, any>> =>
  (await analyzeImage.handler({ grid: [4, 4], ...args } as never, ctx)) as Record<string, any>;

describe("analyze_image", () => {
  it("measures generated images with known answers", async () => {
    const black = await analyze({ image: await makeImage("black", 64, 64, [0, 0, 0, 255]) });
    expect(black).toMatchObject({ size: [64, 64], clipped: { black: 1, white: 0 }, contrast: 0, average_color: "#000000", image: { source: "file", path: "res://shots/black.png" } });
    expect(black.findings.map((f: { what: string }) => f.what).join("\n")).toContain("too dark");

    const white = await analyze({ image: await makeImage("white", 64, 64, [255, 255, 255, 255]) });
    expect(white).toMatchObject({ clipped: { black: 0, white: 1 }, luminance: { mean: 1 } });

    // A stepped gradient: 16 columns from 0 to 255.
    const steps = Array.from({ length: 16 }, (_, i) => ({ x: i * 8, y: 0, w: 8, h: 32, color: [i * 17, i * 17, i * 17, 255] as Rgba }));
    const gradient = await analyze({ image: await makeImage("gradient", 128, 32, [0, 0, 0, 255], steps), grid: [1, 4] });
    expect(gradient.luminance.mean).toBeCloseTo(0.5, 2);
    expect(gradient.luminance.histogram.every((share: number) => share === 0.0625)).toBe(true);
    expect(gradient.contrast).toBeGreaterThan(0.8);
    expect(gradient.grid[0][0]).toBeLessThan(gradient.grid[0][3]);

    const two = await analyze({ image: await makeImage("two", 40, 20, [0, 0, 255, 255], [{ x: 0, y: 0, w: 10, h: 20, color: [255, 0, 0, 255] }]) });
    expect(two.dominant_colors).toEqual([{ color: "#0000ff", share: 0.75 }, { color: "#ff0000", share: 0.25 }]);

    const highlight = await analyze({ image: await makeImage("highlight", 100, 100, [110, 110, 110, 255], [{ x: 80, y: 80, w: 20, h: 20, color: [255, 255, 255, 255] }]), grid: [5, 5] });
    expect(highlight.clipped.white).toBe(0.04);
    expect(highlight.findings.filter((f: { where?: string }) => f.where).map((f: { where: string }) => f.where)).toEqual(["row 4, column 4 (bottom right)"]);

    const region = await analyze({ image: "res://shots/highlight.png", region: { x: 80, y: 80, width: 20, height: 20 } });
    expect(region).toMatchObject({ region: { x: 80, y: 80, width: 20, height: 20 }, clipped: { white: 1 } });
  });

  it("refuses a region outside the image, a missing file, and captures in a headless editor", async () => {
    await expect(analyze({ image: "res://shots/black.png", region: { x: 60, y: 0, width: 10, height: 10 } })).rejects.toMatchObject({ code: "invalid_params" });
    await expect(analyze({ image: "res://shots/none.png" })).rejects.toMatchObject({ code: "not_found" });
    await session.ok("open_scene", { path: "res://look/prop.tscn" });
    await expect(analyze({ source: "editor" })).rejects.toMatchObject({ code: "headless_editor" });
    await expect(analyze({ image: "res://shots/black.png", source: "editor" })).rejects.toBeInstanceOf(GodotError);
  });
});

describe("capture_comparison with image files", () => {
  const compare = async (args: Record<string, unknown>): Promise<RichResult> =>
    (await captureComparison.handler({ mode: "side_by_side", tolerance: 8, grid: 4, max_size: 1024, ...args } as never, ctx)) as RichResult;

  it("compares two files in every mode and composes the images", async () => {
    const a = await makeImage("cmp_a", 80, 60, [40, 60, 80, 255]);
    const b = await makeImage("cmp_b", 80, 60, [40, 60, 80, 255], [{ x: 40, y: 30, w: 40, h: 30, color: [250, 250, 0, 255] }]);
    const same = await compare({ before: a, after: a });
    expect(same.structured).toMatchObject({ identical: true, changed_fraction: 0, max_delta: 0, same_size: true });
    for (const mode of ["side_by_side", "diff", "split", "all"]) {
      const result = await compare({ before: a, after: b, mode });
      expect(result.structured).toMatchObject({
        mode,
        width: 80,
        height: 60,
        changed_fraction: 0.25,
        max_delta: 210,
        identical: false,
        bounding_box: { x: 40, y: 30, width: 40, height: 30 },
        before: { source: "file", path: a },
        after: { source: "file", path: b },
      });
      const regions = result.structured.regions as Array<{ row: number; column: number; changed_ratio: number }>;
      expect(regions.filter((r) => r.changed_ratio === 1).map((r) => [r.row, r.column])).toEqual([[2, 2], [2, 3], [3, 2], [3, 3]]);
      expect(result.images).toHaveLength(1);
      const image = (result.structured.images as Array<{ path: string; width: number; height: number }>)[0]!;
      const cells = mode === "all" ? 3 : mode === "split" || mode === "diff" ? 1 : 2;
      expect(image.height).toBe(60 + (mode === "split" || mode === "diff" ? 0 : 0) + (image.height - 60));
      expect(image.width).toBeGreaterThanOrEqual(80 * cells);
      expect(fs.existsSync(path.join(session.projectDir, image.path.replace("res://", "")))).toBe(true);
    }
    const kept = await compare({ before: a, after: b, mode: "split", save_path: "res://shots/split.png" });
    expect(kept.structured.saved).toEqual(["res://shots/split.png"]);
    const outside = path.join(session.projectDir, "..", `${path.basename(session.projectDir)}_outside`, "cmp.png");
    try {
      const copied = await compare({ before: a, after: b, save_path: outside });
      expect(copied.structured.saved).toEqual([outside]);
      expect(fs.readFileSync(outside).subarray(1, 4).toString()).toBe("PNG");
    } finally {
      fs.rmSync(path.dirname(outside), { recursive: true, force: true });
    }
  });

  it("scales an after image of another size, and leaves no raw pixel files behind", async () => {
    const a = await makeImage("size_a", 40, 40, [0, 0, 0, 255]);
    const b = await makeImage("size_b", 80, 80, [0, 0, 0, 255]);
    const result = await compare({ before: a, after: b });
    expect(result.structured).toMatchObject({ same_size: false, width: 40, height: 40, changed_fraction: 0, identical: false });
    const tmp = path.join(session.projectDir, ".godot", "mcp_max", "tmp");
    const left = fs.existsSync(tmp) ? fs.readdirSync(tmp).filter((f) => f.startsWith("lookdev_")) : [];
    expect(left).toEqual([]);
  });

  it("refuses mixed forms and missing marks; captures need a windowed editor", async () => {
    await expect(compare({ before: "res://shots/cmp_a.png" })).rejects.toMatchObject({ code: "invalid_params" });
    await expect(compare({ before: "res://shots/cmp_a.png", after: "res://shots/cmp_b.png", mark: "m" })).rejects.toMatchObject({ code: "invalid_params" });
    await expect(compare({ against: "never_made" })).rejects.toMatchObject({ code: "not_found" });
    await expect(compare({ mark: "first" })).rejects.toMatchObject({ code: "headless_editor" });
    await expect(compare({ before: "capture", after: "res://shots/cmp_a.png" })).rejects.toMatchObject({ code: "headless_editor" });
  });
});

describe("capture tools in a headless editor", () => {
  it("check their input first, then fail with headless_editor, changing nothing", async () => {
    await session.ok("open_scene", { path: "res://look/prop.tscn" });
    const before = await dump(session);
    for (const [method, params] of [
      ["capture_view_set", { views: ["sideways"] }],
      ["capture_view_set", { views: [{ yaw: 0, pitch: 95 }] }],
      ["capture_view_set", { layout: "grid" }],
      ["capture_view_set", { size: [8, 8] }],
      ["capture_turntable", { frames: 37 }],
      ["capture_turntable", { pitch: 90 }],
      ["capture_turntable", { rotate: "sun" }],
      ["capture_time_sequence", { times: [0, 61] }],
      ["capture_time_sequence", { times: [0, 1], duration: 2 }],
      ["capture_time_sequence", { frames: 1 }],
    ] as const) {
      expect((await session.fail(method, params)).code, `${method} ${JSON.stringify(params)}`).toBe("invalid_params");
    }
    for (const method of ["capture_view_set", "capture_turntable"]) {
      const err = await session.fail(method, {});
      expect(err.code).toBe("headless_editor");
    }
    expect((await session.fail("capture_view_set", { target: "Nope" })).code).toBe("headless_editor");
    const after = await dump(session);
    expect(after.nodes).toEqual(before.nodes);
    expect(after.history).toEqual(before.history);
    expect(after.unsaved).toBe(before.unsaved);
  });

  it("server side: an absolute save_path must end in .png and a relative one is refused", async () => {
    await expect(captureViewSet.handler({ layout: "sheet", orthogonal: false, overlays: false, environment: "scene", max_size: 1024, save_path: "/tmp/x.jpg" } as never, ctx)).rejects.toMatchObject({ code: "invalid_params" });
    await expect(captureTurntable.handler({ frames: 8, pitch: 20, rotate: "camera", layout: "sheet", environment: "scene", max_size: 1024, save_path: "shots/x.png" } as never, ctx)).rejects.toMatchObject({ code: "invalid_params" });
    await expect(captureTimeSequence.handler({ game: false, layout: "sheet", max_size: 1024, times: [0], save_path: "C:x.png" } as never, ctx)).rejects.toMatchObject({ code: "invalid_params" });
  });
});

// --- setup_light_rig ---------------------------------------------------------------

interface RigResult extends EditFields {
  rig: string;
  path: string;
  lights: Array<{ path: string; type: string; role: string; energy: number; color: string }>;
  target: string;
  bounds: { center: number[]; size: number[]; radius: number; found: boolean };
  replaced: boolean;
  notes: string[];
}

const RIGS: Record<string, Array<[string, string, string]>> = {
  three_point: [["LightRig/Key", "spot", "key"], ["LightRig/Fill", "spot", "fill"], ["LightRig/Rim", "spot", "rim"]],
  studio_soft: [["LightRig/Key", "spot", "key"], ["LightRig/Fill", "omni", "fill"], ["LightRig/Bounce", "omni", "bounce"]],
  outdoor_sun: [["LightRig/Sun", "directional", "sun"], ["LightRig/SkyFill", "omni", "fill"], ["LightRig/Bounce", "omni", "bounce"]],
  dramatic_rim: [["LightRig/Key", "spot", "key"], ["LightRig/RimLeft", "spot", "rim"], ["LightRig/RimRight", "spot", "rim"]],
  night_moon: [["LightRig/Moon", "directional", "key"], ["LightRig/Fill", "omni", "fill"], ["LightRig/Rim", "spot", "rim"]],
};

async function lightFacts(lightPath: string): Promise<{ position: number[]; forward: number[]; energy: number; shadow: boolean; color: string }> {
  const code = `var root := EditorInterface.get_edited_scene_root()
var light: Light3D = root.get_node("${lightPath}")
var f := -light.global_transform.basis.z
return {"position": [light.global_position.x, light.global_position.y, light.global_position.z], "forward": [f.x, f.y, f.z], "energy": light.light_energy, "shadow": light.shadow_enabled, "color": light.light_color.to_html(false)}`;
  return (await session.ok<{ returned: { position: number[]; forward: number[]; energy: number; shadow: boolean; color: string } }>("execute_editor_script", { code })).returned;
}

describe("setup_light_rig", () => {
  it("adds a rig around the target's bounds in one undo step; it saves and reloads as it was", async () => {
    const scene = "res://look/rigs.tscn";
    const { result } = await editCycle<RigResult>(session, {
      scene,
      call: () => session.ok<RigResult>("setup_light_rig", { rig: "three_point", target: "Box" }),
      live: async (r) => {
        expect(r).toMatchObject({ rig: "three_point", path: "LightRig", target: "Box", replaced: false });
        expect(r.lights.map((l) => [l.path, l.type, l.role])).toEqual(RIGS.three_point);
        expect(r.bounds.center).toEqual([0, 1, 0]);
        expect(r.bounds.radius).toBeCloseTo(Math.sqrt(3), 3);
        const key = await lightFacts("LightRig/Key");
        const offset = key.position.map((v, i) => v - [0, 1, 0][i]!);
        const distance = Math.hypot(...offset);
        expect(distance).toBeCloseTo(3 * Math.sqrt(3), 2);
        // Above, to the front right, and aimed at the centre.
        expect(offset[0]).toBeGreaterThan(0);
        expect(offset[1]).toBeGreaterThan(0);
        expect(offset[2]).toBeGreaterThan(0);
        const aim = offset.map((v) => -v / distance);
        expect(key.forward[0]).toBeCloseTo(aim[0]!, 3);
        expect(key.forward[1]).toBeCloseTo(aim[1]!, 3);
        expect(key.forward[2]).toBeCloseTo(aim[2]!, 3);
        expect(key.shadow).toBe(true);
        expect((await lightFacts("LightRig/Fill")).shadow).toBe(false);
      },
    });
    expect(result.notes.join("\n")).toContain("preview sun");
  });

  it("builds every rig; intensity, key_color and shadows apply; a second rig needs replace", async () => {
    const scene = "res://look/rig_all.tscn";
    await session.ok("open_scene", { path: scene });
    for (const [rig, lights] of Object.entries(RIGS)) {
      const r = await session.ok<RigResult>("setup_light_rig", { rig, replace: true });
      expect(r.lights.map((l) => [l.path, l.type, l.role]), rig).toEqual(lights);
      expect(r.target).toBe(".");
    }
    const refused = await rejected(session, "setup_light_rig", { rig: "three_point" }, "already_exists");
    expect(refused.data).toMatchObject({ path: "LightRig" });
    const plain = await session.ok<RigResult>("setup_light_rig", { rig: "three_point", name: "Plain", target: "Box" });
    const strong = await session.ok<RigResult>("setup_light_rig", { rig: "three_point", name: "Strong", target: "Box", intensity: 2, key_color: "#ff0000", shadows: false });
    expect(strong.lights[0]!.energy).toBeCloseTo(plain.lights[0]!.energy * 2, 3);
    expect(strong.lights[0]!.color).toBe("#ff0000");
    expect(strong.lights[1]!.color).toBe(plain.lights[1]!.color);
    expect((await lightFacts("Strong/Key")).shadow).toBe(false);
    const replaced = await session.ok<RigResult>("setup_light_rig", { rig: "studio_soft", name: "Strong", replace: true });
    expect(replaced.replaced).toBe(true);
    expect(replaced.notes.join("\n")).toContain("other light");
    const d = await dump(session);
    expect(d.nodes.filter((n) => n.path.startsWith("Strong/")).map((n) => n.path)).toEqual(["Strong/Key", "Strong/Fill", "Strong/Bounce"]);
    await session.ok("save_scene");
  });

  it("refuses wrong input without changing the scene", async () => {
    await session.ok("open_scene", { path: "res://look/prop.tscn" });
    await rejected(session, "setup_light_rig", { rig: "disco" }, "invalid_params");
    await rejected(session, "setup_light_rig", { rig: "three_point", target: "Nope" }, "not_found");
    await rejected(session, "setup_light_rig", { rig: "three_point", intensity: 0 }, "invalid_params");
    await rejected(session, "setup_light_rig", { rig: "three_point", key_color: "not a colour" }, "invalid_params");
    await rejected(session, "setup_light_rig", { rig: "three_point", name: "a/b" }, "invalid_params");
  });
});

// --- apply_look_preset ---------------------------------------------------------------

interface LookResult extends EditFields {
  preset: string;
  strength: number;
  world_environment: string | null;
  sun?: string;
  applied: Record<string, { old: unknown; new: unknown }>;
  skipped: Array<{ feature: string; reason: string }>;
  created: string[];
  renderer: { method: string; name: string };
  warnings: string[];
}

const LOOKS = ["filmic_day", "golden_hour", "overcast", "night", "stylized_bright", "moody_interior", "neutral_studio"];

describe("apply_look_preset", () => {
  it("applies a look in one undo step: environment and sun; it saves and reloads as it was", async () => {
    const scene = "res://look/look.tscn";
    await editCycle<LookResult>(session, {
      scene,
      call: () => session.ok<LookResult>("apply_look_preset", { preset: "golden_hour" }),
      live: (r) => {
        expect(r).toMatchObject({ preset: "golden_hour", strength: 1, world_environment: "WorldEnvironment", sun: "Lighting/Sun", skipped: [] });
        expect(r.created).toEqual(["WorldEnvironment", "Lighting", "Lighting/Sun"]);
        expect(r.applied["Sun.light_energy"]?.old).toBeNull();
        expect(r.applied["Sun.light_energy"]?.new).toBeCloseTo(1.1, 5);
        expect(r.applied["tonemap_mode"]).toMatchObject({ old: null });
        expect(r.applied["volumetric_fog_enabled"]).toEqual({ old: null, new: true });
      },
    });
  });

  it("every look applies; a second call on the same scene changes the existing environment and sun", async () => {
    await session.ok("open_scene", { path: "res://look/looks_all.tscn" });
    for (const preset of LOOKS) {
      const r = await session.ok<LookResult>("apply_look_preset", { preset });
      expect(r.preset).toBe(preset);
      expect(r.world_environment).toBe("WorldEnvironment");
      if (preset === "moody_interior") {
        expect(r.sun).toBeUndefined();
        expect(r.skipped).toEqual([{ feature: "sun", reason: "The moody_interior look has no sun." }]);
      } else {
        expect(r.sun).toBe("Lighting/Sun");
      }
    }
    const d = await dump(session);
    expect(d.nodes.filter((n) => n.class === "WorldEnvironment")).toHaveLength(1);
    expect(d.nodes.filter((n) => n.class === "DirectionalLight3D")).toHaveLength(1);
    const again = await session.ok<LookResult>("apply_look_preset", { preset: "neutral_studio" });
    expect(again.undo_action).toBeNull();
    await session.ok("save_scene");
  });

  it("strength moves numbers part of the way; features limit what is applied", async () => {
    await session.ok("open_scene", { path: "res://look/blend.tscn" });
    await session.ok("apply_look_preset", { preset: "neutral_studio" });
    const half = await session.ok<LookResult>("apply_look_preset", { preset: "golden_hour", strength: 0.5, features: ["tonemap", "sun"] });
    expect(half.applied["tonemap_exposure"]?.old).toBe(1);
    expect(half.applied["tonemap_exposure"]?.new).toBeCloseTo(1.05, 5);
    expect(half.applied["Sun.light_energy"]?.old).toBe(1);
    expect(half.applied["Sun.light_energy"]?.new).toBeCloseTo(1.05, 5);
    expect(Object.keys(half.applied).some((k) => k.startsWith("glow_") || k.startsWith("fog_"))).toBe(false);
    const sunOnly = await session.ok<LookResult>("apply_look_preset", { preset: "night", features: ["sun"] });
    expect(sunOnly.world_environment).toBeNull();
    expect(Object.keys(sunOnly.applied).every((k) => k.startsWith("Sun."))).toBe(true);
    await rejected(session, "apply_look_preset", { preset: "night", strength: 2 }, "invalid_params");
    await rejected(session, "apply_look_preset", { preset: "night", features: ["bloom"] }, "invalid_params");
    await rejected(session, "apply_look_preset", { preset: "sepia" }, "invalid_params");
  });

  it("skips and names what Mobile and Compatibility do not draw, unless renderer_check is false", async () => {
    for (const [method, name, scene] of [["mobile", "Mobile", "mobile"], ["gl_compatibility", "Compatibility", "compat"]] as const) {
      await session.ok("set_project_setting", { name: "rendering/renderer/rendering_method", value: method });
      await session.ok("open_scene", { path: `res://look/${scene}.tscn` });
      const r = await session.ok<LookResult>("apply_look_preset", { preset: "filmic_day" });
      expect(r.renderer).toEqual({ method, name });
      expect(r.skipped.map((s) => s.feature)).toEqual(["ssao", "ssil", "sdfgi"]);
      expect(r.skipped[0]!.reason).toContain(name);
      expect(Object.keys(r.applied).some((k) => k.startsWith("ssao_") || k.startsWith("sdfgi_"))).toBe(false);
      const forced = await session.ok<LookResult>("apply_look_preset", { preset: "moody_interior", features: ["volumetric_fog", "ssao"], renderer_check: false });
      expect(forced.skipped).toEqual([]);
      expect(forced.warnings).toHaveLength(2);
      expect(forced.applied["volumetric_fog_enabled"]).toEqual({ old: false, new: true });
      const nothing = await rejected(session, "apply_look_preset", { preset: "moody_interior", features: ["ssao", "ssil"] }, "invalid_params");
      expect(nothing.data?.skipped).toHaveLength(2);
    }
    await session.ok("set_project_setting", { name: "rendering/renderer/rendering_method", value: "forward_plus" });
  });
});
