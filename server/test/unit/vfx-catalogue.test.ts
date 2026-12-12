import { describe, expect, it } from "vitest";
import { BUNDLED_LIBRARY, parseDefault, parseRecipe, parseTemplate, readRecipes, readTemplates } from "../../src/tools/vfx-catalogue.js";

const SAMPLE = `/* @template
{
	"title": "Sample",
	"category": "fx",
	"for": "3d",
	"description": "A sample.",
	"renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "no"},
	"textures": {"noise": {"type": "noise"}}
}
*/
shader_type spatial;

/** Main colour. */
uniform vec4 tint : source_color = vec4(1.0, 0.5, 0.0, 1.0);
/**
 * How far it has gone,
 * from 0 to 1.
 */
uniform float progress : hint_range(0.0, 1.0) = 0.25;
/** Whether to glow. */
uniform bool glow = true;
uniform sampler2D screen : hint_screen_texture, filter_linear;
uniform sampler2D depth : hint_depth_texture;
/** Breakup. */
uniform sampler2D noise : repeat_enable;
/** Offset. */
uniform vec2 offset = vec2(0.5);

void fragment() {}
`;

describe("the VFX catalogue reader", () => {
  it("reads a template's header and its uniforms as parameters", () => {
    const t = parseTemplate("sample", SAMPLE);
    expect(t).toMatchObject({ name: "sample", title: "Sample", category: "fx", shader_type: "spatial", for: "3d" });
    expect(t.renderers.compatibility).toBe("no");
    // The screen and depth samplers are filled by the engine: not parameters.
    expect(t.params.map((p) => p.name)).toEqual(["tint", "progress", "glow", "noise", "offset"]);
    const byName = Object.fromEntries(t.params.map((p) => [p.name, p]));
    expect(byName.tint).toMatchObject({ type: "vec4", default: "#ff8000ff", description: "Main colour." });
    expect(byName.progress).toMatchObject({ default: 0.25, range: [0, 1], description: "How far it has gone, from 0 to 1." });
    expect(byName.glow!.default).toBe(true);
    expect(byName.noise!.texture).toEqual({ type: "noise" });
    expect(byName.offset!.default).toEqual([0.5, 0.5]);
  });

  it("refuses a template without its header block", () => {
    expect(() => parseTemplate("bare", "shader_type spatial;\n")).toThrow(/@template/);
  });

  it("parses defaults: numbers, booleans, vectors and colours", () => {
    expect(parseDefault("2", "int", "")).toBe(2);
    expect(parseDefault("1.5", "float", "")).toBe(1.5);
    expect(parseDefault("false", "bool", "")).toBe(false);
    expect(parseDefault("vec3(1.0, 2.0, 3.0)", "vec3", "")).toEqual([1, 2, 3]);
    expect(parseDefault("vec3(0.0, 0.0, 1.0)", "vec3", "source_color")).toBe("#0000ffff");
    // A colour brighter than 1 stays a list (HDR).
    expect(parseDefault("vec4(2.0, 1.0, 0.0, 1.0)", "vec4", "source_color")).toEqual([2, 1, 0, 1]);
    expect(parseDefault(undefined, "float", "")).toBeNull();
  });

  it("reads a recipe's layers as parts and adds the common parameters", () => {
    const r = parseRecipe(
      "puff",
      JSON.stringify({
        title: "Puff", category: "impact", dimension: "3d", one_shot: true, duration: 1.2, palette: ["#ffffff"],
        layers: [
          { name: "Smoke", kind: "particles", role: "core" },
          { name: "Glow", kind: "mesh", shader: "soft_glow", if: "glow" },
        ],
        animation: { length: 1 },
        params: [{ name: "glow", type: "bool", default: true, description: "Adds a glow." }],
      }),
    );
    expect(r.parts).toEqual([
      { name: "Smoke", kind: "particles", role: "core" },
      { name: "Glow", kind: "mesh", role: "mesh", shader: "soft_glow", optional: "glow" },
      { name: "AnimationPlayer", kind: "animation", role: "animation" },
    ]);
    expect(r.params.map((p) => p.name)).toEqual(["scale", "color", "colors", "intensity", "duration", "amount", "glow"]);
    expect(r.one_shot).toBe(true);
    expect(r.params.find((p) => p.name === "scale")?.default).toBe(1);
  });

  it("takes the scale default from a recipe's default_scale; the bundled 2D effects use it", () => {
    const r = parseRecipe("big", JSON.stringify({ title: "Big", category: "2d", dimension: "2d", default_scale: 2, layers: [] }));
    expect(r.params.find((p) => p.name === "scale")?.default).toBe(2);
    const recipes = readRecipes(BUNDLED_LIBRARY);
    const scaleOf = (name: string): unknown => recipes.find((x) => x.name === name)?.params.find((p) => p.name === "scale")?.default;
    for (const name of ["hit_spark_2d", "sparkle_2d", "dust_2d", "confetti_2d", "explosion_2d"]) expect(scaleOf(name), name).toBe(2);
    for (const name of ["rain_2d", "snow_2d", "explosion"]) expect(scaleOf(name), name).toBe(1);
  });

  it("reads the bundled library", () => {
    const templates = readTemplates(BUNDLED_LIBRARY);
    expect(templates.length).toBeGreaterThanOrEqual(33);
    expect(new Set(templates.map((t) => t.category))).toEqual(new Set(["surface", "stylized", "fx", "water", "canvas_2d", "post"]));
    const recipes = readRecipes(BUNDLED_LIBRARY);
    expect(recipes).toHaveLength(28);
    expect(new Set(recipes.map((r) => r.category))).toEqual(new Set(["impact", "fire", "magic", "weather", "ambient", "2d"]));
  });
});
