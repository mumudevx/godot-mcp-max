import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { BUNDLED_LIBRARY, readRecipes, readTemplates, type TemplateParam } from "../../src/tools/vfx-catalogue.js";
import { comparable, dump, editCycle, node, rejected, type EditFields, type SceneDump } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";

/**
 * The shader and effect library in a headless editor: every template
 * compiles with its defaults and with every parameter set,
 * create_shader_from_template writes files and materials in one undo step,
 * every recipe builds and reloads in a fresh editor, set_vfx_params tunes an
 * effect as a whole, the renderer fallbacks and the post effect stack.
 * Rendering checks run in test/windowed/vfx-windowed.test.ts.
 */

const TEMPLATES = readTemplates(BUNDLED_LIBRARY);
const RECIPES = readRecipes(BUNDLED_LIBRARY);
const CONTROLLER = path.join(BUNDLED_LIBRARY, "..", "templates", "vfx_effect.gd");

const WORLD_3D = `[gd_scene format=3]

[sub_resource type="BoxMesh" id="BoxMesh_1"]

[sub_resource type="StandardMaterial3D" id="Base_1"]
albedo_color = Color(0.8, 0.2, 0.2, 1)

[node name="World" type="Node3D"]

[node name="Box" type="MeshInstance3D" parent="."]
mesh = SubResource("BoxMesh_1")

[node name="Crate" type="MeshInstance3D" parent="."]
transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 3, 0, 0)
mesh = SubResource("BoxMesh_1")
material_override = SubResource("Base_1")
`;

const WORLD_2D = `[gd_scene format=3]

[node name="World2D" type="Node2D"]

[node name="Sprite" type="Sprite2D" parent="."]
`;

function writeWorlds(dir: string): void {
  fs.mkdirSync(path.join(dir, "fx"), { recursive: true });
  fs.writeFileSync(path.join(dir, "fx", "world.tscn"), WORLD_3D);
  fs.writeFileSync(path.join(dir, "fx", "world_2d.tscn"), WORLD_2D);
  fs.writeFileSync(path.join(dir, "fx", "recipes_3d.tscn"), `[gd_scene format=3]\n\n[node name="Recipes" type="Node3D"]\n`);
  fs.writeFileSync(path.join(dir, "fx", "recipes_2d.tscn"), `[gd_scene format=3]\n\n[node name="Recipes2D" type="Node2D"]\n`);
}

/** A value other than the default for a parameter. */
function otherValue(param: TemplateParam): unknown {
  const d = param.default;
  if (param.type === "bool") return !(d as boolean);
  if (param.type === "int") return (d as number) + 1;
  if (param.type === "float") {
    if (param.range) return Number((param.range[0] + (param.range[1] - param.range[0]) * 0.37).toFixed(3));
    return Number(((d as number) * 1.5 + 0.1).toFixed(3));
  }
  if (typeof d === "string") return "#3366cc";
  if (Array.isArray(d)) return (d as number[]).map((v) => Number((v * 0.5 + 0.1).toFixed(3)));
  return undefined;
}

function otherValues(params: TemplateParam[]): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const param of params) {
    if (param.type.startsWith("sampler")) continue;
    const value = otherValue(param);
    if (value !== undefined) out[param.name] = value;
  }
  return out;
}

interface Validated {
  valid: boolean;
  errors: Array<{ line: number; message: string }>;
}

interface TemplateMade extends EditFields {
  template: string;
  shader: string;
  material?: string;
  assigned?: { node: string; slot: string; target: string };
  params: Record<string, unknown>;
  created: string[];
  fallback?: Record<string, unknown>;
  notes: string[];
  warnings: string[];
}

interface VfxMade extends EditFields {
  recipe: string;
  path: string;
  effect_scene?: string;
  nodes: Array<{ path: string; type: string; role: string }>;
  created: string[];
  duration: number;
  one_shot: boolean;
  autoplay: boolean;
  fallback?: Array<Record<string, unknown>>;
  notes: string[];
  warnings: string[];
}

interface VfxTuned extends EditFields {
  changed: Array<{ node: string; property: string; old_value: unknown; value: unknown }>;
  conflicts: unknown[];
  added: unknown[];
  removed: unknown[];
  params: Record<string, unknown>;
  dry_run: boolean;
  file?: string;
  saved?: boolean;
}

interface PostMade extends EditFields {
  effect: string;
  path: string;
  material_node: string;
  method: string;
  stack: Array<{ name: string; effect: string; layer?: number; enabled: boolean }>;
  replaced?: boolean;
}

const text = (session: ToolSession, res: string): string => fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");
const exists = (session: ToolSession, res: string): boolean => fs.existsSync(path.join(session.projectDir, res.replace("res://", "")));

describe("the library files", () => {
  it("has the templates and recipes the catalogue lists, each file named as its entry", () => {
    const names = TEMPLATES.map((t) => t.name);
    for (const required of [
      "triplanar", "detail_blend", "emissive_pulse", "vertex_wind", "toon", "outline", "fresnel_rim", "matcap",
      "dissolve", "hologram", "force_field", "energy_scroll", "hit_flash", "distortion", "soft_particle_additive",
      "water_stylized", "water_simple", "outline_2d", "flash_2d", "dissolve_2d", "wave_2d", "shine_2d",
      "palette_swap_2d", "shadow_2d", "vignette", "chromatic_aberration", "film_grain", "pixelate", "color_grade",
      "crt", "blur", "edge_outline", "underwater",
    ]) {
      expect(names).toContain(required);
    }
    expect(TEMPLATES.filter((t) => t.category === "post")).toHaveLength(9);
    expect(RECIPES.map((r) => r.name).sort()).toEqual(
      [
        "explosion", "hit_spark", "muzzle_flash", "dust_puff", "shockwave", "campfire", "torch", "fire_trail", "aura",
        "portal", "heal", "pickup_sparkle", "energy_orb", "lightning_flash", "rain", "snow", "fog_bank", "dust_motes",
        "fireflies", "falling_leaves", "god_rays", "hit_spark_2d", "explosion_2d", "dust_2d", "sparkle_2d", "rain_2d",
        "snow_2d", "confetti_2d",
      ].sort(),
    );
    // Every shader a recipe uses is a template of the library.
    for (const recipe of RECIPES) {
      for (const part of recipe.parts) if (part.shader) expect(names, `${recipe.name}/${part.name}`).toContain(part.shader);
    }
    // Parameter names: lower snake case, each with a description.
    for (const template of TEMPLATES) {
      for (const param of template.params) {
        expect(param.name, template.name).toMatch(/^[a-z][a-z0-9_]*$/);
        expect(param.description.length, `${template.name}.${param.name}`).toBeGreaterThan(5);
      }
    }
    for (const recipe of RECIPES) for (const param of recipe.params) expect(String(param.name)).toMatch(/^[a-z][a-z0-9_]*$/);
  });
});

describe("shader templates", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await ToolSession.start(writeWorlds);
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("every template compiles with its defaults and with every parameter set", async () => {
    const failures: string[] = [];
    for (const template of TEMPLATES) {
      const plain = await session.ok<TemplateMade>("create_shader_from_template", { template: template.name, path: `res://t/${template.name}.gdshader` });
      expect(plain.shader).toBe(`res://t/${template.name}.gdshader`);
      const checked = await session.ok<Validated>("validate_shader", { path: plain.shader });
      if (!checked.valid) failures.push(`${template.name}: ${JSON.stringify(checked.errors)}`);
      // The values written into the shader as its defaults...
      const values = otherValues(template.params);
      const set = await session.ok<TemplateMade>("create_shader_from_template", {
        template: template.name, path: `res://t/${template.name}_set.gdshader`, params: values,
      });
      const setChecked = await session.ok<Validated>("validate_shader", { path: set.shader });
      if (!setChecked.valid) failures.push(`${template.name} (every parameter): ${JSON.stringify(setChecked.errors)}`);
      // ...and onto a material.
      const material = await session.ok<TemplateMade>("create_shader_from_template", {
        template: template.name, path: `res://t/${template.name}_m.gdshader`, material_path: `res://t/${template.name}.tres`, params: values,
      });
      expect(material.material).toBe(`res://t/${template.name}.tres`);
      for (const [name, value] of Object.entries(values)) {
        const got = material.params[name];
        if (typeof value === "number") expect(got as number, `${template.name}.${name}`).toBeCloseTo(value, 3);
        else if (typeof value === "boolean") expect(got, `${template.name}.${name}`).toBe(value);
      }
      const materialText = text(session, `res://t/${template.name}.tres`);
      expect(materialText).toContain(`path="res://t/${template.name}_m.gdshader"`);
      for (const param of template.params.filter((p) => p.texture)) {
        expect(exists(session, `res://t/${template.name}_m_${param.name}.tres`), `${template.name}.${param.name} texture`).toBe(true);
      }
    }
    expect(failures).toEqual([]);
    // The template text needs nothing from the addon.
    for (const file of fs.readdirSync(path.join(session.projectDir, "t"))) {
      if (file.endsWith(".gdshader")) expect(fs.readFileSync(path.join(session.projectDir, "t", file), "utf8")).not.toContain("godot_mcp_max");
    }
  }, 300_000);

  it("assigns a new material in one undo step that survives save and a fresh editor", async () => {
    await editCycle(session, {
      scene: "res://fx/world.tscn",
      call: () => session.ok<TemplateMade>("create_shader_from_template", { template: "dissolve", assign_to: "Box", params: { progress: 0.4 } }),
      live: (result, after) => {
        expect(result.assigned).toEqual({ node: "Box", slot: "override", target: "material_override" });
        expect(result.created).toContain("res://shaders/dissolve.gdshader");
        expect(result.params.progress).toBeCloseTo(0.4, 5);
        expect(node(after, "Box").properties.material_override).toBeTruthy();
      },
      disk: (saved) => {
        expect(saved).toContain('path="res://shaders/dissolve.gdshader"');
        expect(saved).toContain("shader_parameter/progress = 0.4");
      },
    });
  }, 120_000);

  it("puts the material in each slot: overlay, next pass, a surface and a 2D node", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    const overlay = await session.ok<TemplateMade>("create_shader_from_template", {
      template: "fresnel_rim", assign_to: { node: "Box", slot: "overlay" }, overwrite: true,
    });
    expect(overlay.assigned).toEqual({ node: "Box", slot: "overlay", target: "material_overlay" });
    const outline = await session.ok<TemplateMade>("create_shader_from_template", { template: "outline", assign_to: "Crate", overwrite: true });
    expect(outline.assigned?.slot).toBe("next_pass");
    const surface = await session.ok<TemplateMade>("create_shader_from_template", {
      template: "hologram", assign_to: { node: "Box", surface: 0 }, overwrite: true,
    });
    expect(surface.assigned?.target).toBe("surface_material_override/0");
    const live = await dump(session);
    expect(node(live, "Box").properties.material_overlay).toBeTruthy();
    expect(node(live, "Box").properties["surface_material_override/0"]).toBeTruthy();
    await session.ok("save_scene");
    const saved = text(session, "res://fx/world.tscn");
    expect(saved).toContain("next_pass = SubResource(");
    expect(saved).toContain('path="res://shaders/outline.gdshader"');

    await session.ok("open_scene", { path: "res://fx/world_2d.tscn" });
    const sprite = await session.ok<TemplateMade>("create_shader_from_template", { template: "outline_2d", assign_to: "Sprite", overwrite: true });
    expect(sprite.assigned).toEqual({ node: "Sprite", slot: "override", target: "material" });
    // A 3D template on a 2D node is refused, and nothing changes.
    await rejected(session, "create_shader_from_template", { template: "toon", assign_to: "Sprite", path: "res://t/x.gdshader" }, "invalid_params");
    await session.ok("save_scene");
  }, 120_000);

  it("refuses an existing file without overwrite and a parameter the template does not have", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    const before = text(session, "res://shaders/dissolve.gdshader");
    const existing = await rejected(session, "create_shader_from_template", { template: "dissolve" }, "already_exists");
    expect(existing.message).toContain("res://shaders/dissolve.gdshader");
    expect(text(session, "res://shaders/dissolve.gdshader")).toBe(before);
    const unknown = await rejected(session, "create_shader_from_template", { template: "dissolve", params: { colour: "#ff0000" }, path: "res://t/u.gdshader" }, "invalid_params");
    expect(unknown.message).toContain("colour");
    expect((unknown.data as { params: string[] }).params).toContain("edge_color");
    expect(exists(session, "res://t/u.gdshader")).toBe(false);
    await rejected(session, "create_shader_from_template", { template: "no_such_template" }, "not_found");
  });

  it("adds post effects to one stack in layer order, replaces one, and undoes in one step", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    const start = await dump(session);
    const vignette = await session.ok<PostMade>("add_post_process", { effect: "vignette" });
    expect(vignette.method).toBe("canvas_layer");
    const pixelate = await session.ok<PostMade>("add_post_process", { effect: "pixelate", params: { pixel_size: 6 } });
    const edges = await session.ok<PostMade>("add_post_process", { effect: "edge_outline" });
    expect(edges.method).toBe("screen_quad");
    // Stack order follows the layer numbers: pixelate is drawn before vignette.
    const layered = edges.stack.filter((e) => e.layer !== undefined);
    expect(layered.map((e) => e.effect)).toEqual(["pixelate", "vignette"]);
    expect(layered[0]!.layer!).toBeLessThan(layered[1]!.layer!);
    expect(pixelate.stack.map((e) => e.effect).sort()).toEqual(["pixelate", "vignette"]);
    // The same effect again is refused; replace swaps it in place.
    await rejected(session, "add_post_process", { effect: "vignette" }, "already_exists");
    const replaced = await session.ok<PostMade>("add_post_process", { effect: "vignette", params: { strength: 0.9 }, replace: true });
    expect(replaced.replaced).toBe(true);
    expect(replaced.stack.filter((e) => e.effect === "vignette")).toHaveLength(1);
    const withReplace = await dump(session);
    const undone = await session.ok<{ done: boolean; action: string }>("internal.undo");
    expect(undone.action).toBe(replaced.undo_action);
    const afterUndo = await dump(session);
    expect(afterUndo.history.history_count).toBe(withReplace.history.history_count);
    for (let i = 0; i < 3; i++) await session.ok("internal.undo");
    expect((await dump(session)).nodes).toEqual(start.nodes);
    expect(vignette.undo_action).toBeTruthy();
    // The run-time script that shows the hidden layers was written once.
    expect(exists(session, "res://vfx/post_process.gd")).toBe(true);
  });
});

describe("effect recipes", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await ToolSession.start(writeWorlds);
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("every recipe builds and saves as its own scene; a fresh editor loads them all as they were", async () => {
    const made: Record<string, VfxMade> = {};
    let x = 0;
    for (const recipe of RECIPES) {
      const two = recipe.dimension === "2d";
      await session.ok("open_scene", { path: two ? "res://fx/recipes_2d.tscn" : "res://fx/recipes_3d.tscn" });
      const before = await dump(session);
      const result = await session.ok<VfxMade>("create_vfx", { recipe: recipe.name, position: two ? [x * 50, 0] : [x * 3, 0, 0] });
      x++;
      made[recipe.name] = result;
      expect(result.warnings, recipe.name).toEqual([]);
      expect(result.effect_scene).toBe(`res://vfx/${recipe.name}.tscn`);
      expect(result.scene).toBe(two ? "res://fx/recipes_2d.tscn" : "res://fx/recipes_3d.tscn");
      expect(result.one_shot).toBe(recipe.one_shot);
      expect(result.autoplay).toBe(!recipe.one_shot);
      expect(result.duration, recipe.name).toBeGreaterThan(0);
      expect(result.nodes.length, recipe.name).toBeGreaterThan(0);
      const after = await dump(session);
      expect(after.history.history_count, `${recipe.name}: one undo step`).toBe(before.history.history_count + 1);
      const effectScene = text(session, result.effect_scene!);
      expect(effectScene).toContain('path="res://vfx/vfx_effect.gd"');
      expect(effectScene).not.toContain("godot_mcp_max");
      // Every emitter has bounds set by the recipe.
      for (const n of result.nodes.filter((n) => n.type.includes("Particles"))) {
        const props = node(after, n.path).properties;
        expect(props.visibility_aabb ?? props.visibility_rect, `${recipe.name}/${n.path} bounds`).toBeTruthy();
      }
      if (recipe.one_shot) {
        // Saved still: the controller starts it.
        expect(effectScene, recipe.name).not.toMatch(/^emitting = true$/m);
      }
    }
    // The controller in the project is the addon's template, unchanged.
    expect(text(session, "res://vfx/vfx_effect.gd")).toBe(fs.readFileSync(CONTROLLER, "utf8"));
    await session.ok("open_scene", { path: "res://fx/recipes_3d.tscn" });
    await session.ok("save_scene");
    const live3 = await dump(session);
    await session.ok("open_scene", { path: "res://fx/recipes_2d.tscn" });
    await session.ok("save_scene");
    const live2 = await dump(session);
    const effects: Record<string, SceneDump> = {};
    for (const recipe of RECIPES) {
      await session.ok("open_scene", { path: made[recipe.name]!.effect_scene! });
      effects[recipe.name] = await dump(session);
    }

    await session.restart();
    await session.ok("open_scene", { path: "res://fx/recipes_3d.tscn" });
    expect(comparable(await dump(session))).toEqual(comparable(live3));
    await session.ok("open_scene", { path: "res://fx/recipes_2d.tscn" });
    expect(comparable(await dump(session))).toEqual(comparable(live2));
    for (const recipe of RECIPES) {
      await session.ok("open_scene", { path: made[recipe.name]!.effect_scene! });
      expect(comparable(await dump(session)), recipe.name).toEqual(comparable(effects[recipe.name]!));
    }
  }, 600_000);

  it("builds an effect into the scene in one undo step that survives save and a fresh editor", async () => {
    await editCycle(session, {
      scene: "res://fx/world.tscn",
      call: () => session.ok<VfxMade>("create_vfx", { recipe: "campfire", as_scene: false, position: [1, 0, 2] }),
      live: (result, after) => {
        expect(result.effect_scene).toBeUndefined();
        expect(node(after, "Campfire").class).toBe("Node3D");
        for (const n of result.nodes) node(after, n.path);
      },
      disk: (saved) => expect(saved).toContain('[node name="Campfire" type="Node3D" parent="."'),
    });
  }, 120_000);

  it("refuses unknown recipes and parameters, a 3D effect under a 2D parent and an existing effect file", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    await rejected(session, "create_vfx", { recipe: "no_such_effect" }, "not_found");
    const unknown = await rejected(session, "create_vfx", { recipe: "explosion", params: { sise: 2 }, scene_path: "res://vfx/x.tscn" }, "invalid_params");
    expect(unknown.message).toContain("sise");
    expect(JSON.stringify(unknown)).toContain("scale");
    await rejected(session, "create_vfx", { recipe: "explosion", params: { color: "#ff0000", colors: ["#00ff00"] }, scene_path: "res://vfx/x.tscn" }, "invalid_params");
    await session.ok("create_vfx", { recipe: "explosion", scene_path: "res://vfx/once.tscn" });
    await rejected(session, "create_vfx", { recipe: "explosion", scene_path: "res://vfx/once.tscn" }, "already_exists");
    await session.ok("open_scene", { path: "res://fx/world_2d.tscn" });
    await rejected(session, "create_vfx", { recipe: "torch", scene_path: "res://vfx/t2.tscn" }, "invalid_params");
    expect(exists(session, "res://vfx/x.tscn")).toBe(false);
  });
});

describe("set_vfx_params", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await ToolSession.start(writeWorlds);
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    await session.ok("create_vfx", { recipe: "explosion", as_scene: false });
    await session.ok("create_vfx", { recipe: "aura", as_scene: false, position: [4, 0, 0] });
    await session.ok("save_scene");
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("dry_run reports the changes and changes nothing", async () => {
    const before = await dump(session);
    const tuned = await session.ok<VfxTuned>("set_vfx_params", { path: "Explosion", params: { scale: 2 }, dry_run: true });
    expect(tuned.dry_run).toBe(true);
    expect(tuned.changed.length).toBeGreaterThan(5);
    const after = await dump(session);
    expect(after.nodes).toEqual(before.nodes);
    expect(after.history).toEqual(before.history);
  });

  it("scale 2 doubles sizes, ranges and emission shapes, in one undo step", async () => {
    const before = await dump(session);
    const tuned = await session.ok<VfxTuned>("set_vfx_params", { path: "Explosion", params: { scale: 2 } });
    const after = await dump(session);
    expect(after.history.history_count).toBe(before.history.history_count + 1);
    expect(after.history.current_action).toBe(tuned.undo_action);
    const doubled = (suffix: string): void => {
      const entries = tuned.changed.filter((c) => c.property.endsWith(suffix));
      expect(entries.length, `${suffix} changed`).toBeGreaterThan(0);
      for (const c of entries) expect(c.value as number, `${c.node} ${c.property}`).toBeCloseTo((c.old_value as number) * 2, 3);
    };
    doubled("emission_sphere_radius");
    doubled("omni_range");
    expect(after.nodes.find((n) => n.path === "Explosion")?.properties["metadata/vfx_params"]).toEqual({ scale: 2 });
    await session.ok("internal.undo");
    expect((await dump(session)).nodes).toEqual(before.nodes);
    await session.ok("internal.redo");
    expect((await dump(session)).nodes).toEqual(after.nodes);
  });

  it("a new colour reaches every coloured layer", async () => {
    const tuned = await session.ok<VfxTuned>("set_vfx_params", { path: "Aura", params: { color: "#ff6020" } });
    const touched = new Set(tuned.changed.map((c) => c.node.split("|")[0]));
    const aura = (await dump(session)).nodes.filter((n) => n.path.startsWith("Aura/") && n.path.split("/").length === 2);
    const layers = aura.filter((n) => /Particles|Light|MeshInstance/.test(n.class));
    expect(layers.length).toBeGreaterThan(1);
    for (const layer of layers) {
      expect([...touched].some((t) => t === layer.path || t === layer.path.replace(/^Aura\//, "")), `${layer.path} recoloured`).toBe(true);
    }
    // null puts a parameter back to its default.
    const reset = await session.ok<VfxTuned>("set_vfx_params", { path: "Aura", params: { color: null } });
    expect(tuned.params.color).toBe("#ff6020ff");
    expect(reset.params.color).not.toBe("#ff6020ff");
    expect(reset.changed.length).toBe(tuned.changed.length);
  });

  it("changes the effect file of an instance, so every instance changes", async () => {
    await session.ok("open_scene", { path: "res://fx/world_2d.tscn" });
    await session.ok("create_vfx", { recipe: "sparkle_2d", position: [100, 100] });
    await session.ok("save_scene");
    const tuned = await session.ok<VfxTuned>("set_vfx_params", { path: "Sparkle2d", params: { amount: 2 } });
    expect(tuned.file).toBe("res://vfx/sparkle_2d.tscn");
    // The 2D effects are sized for a 1280 x 720 game by their own scale default.
    expect(tuned.params.scale).toBe(2);
    expect(tuned.saved).toBe(true);
    const amounts = tuned.changed.filter((c) => c.property === "amount");
    expect(amounts.length).toBeGreaterThan(0);
    const saved = text(session, "res://vfx/sparkle_2d.tscn");
    for (const c of amounts) expect(saved).toContain(`amount = ${c.value as number}`);
    // Back in the scene that holds the instance, which shows the new values.
    const live = await dump(session);
    expect(live.scene).toBe("res://fx/world_2d.tscn");
    const first = amounts[0]!;
    const shown = live.nodes.find((n) => n.path === `Sparkle2d/${first.node}`);
    expect(shown?.properties.amount).toBe(first.value);
  }, 120_000);

  it("a new colour on a scaled effect changes colours only, and building twice gives the same nodes", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    await session.ok("create_vfx", { recipe: "explosion", as_scene: false, name: "Small", params: { scale: 0.7 }, position: [8, 0, 0] });
    await session.ok("create_vfx", { recipe: "explosion", as_scene: false, name: "Small2", params: { scale: 0.7 }, position: [8, 0, 0] });
    const live = await dump(session);
    const strip = (root: string): unknown =>
      live.nodes.filter((n) => n.path.startsWith(`${root}/`)).map((n) => ({ ...n, path: n.path.slice(root.length), properties: { ...n.properties, name: undefined } }));
    expect(JSON.stringify(strip("Small2"))).toBe(JSON.stringify(strip("Small")));
    const tuned = await session.ok<VfxTuned>("set_vfx_params", { path: "Small", params: { color: "#60a0ff" }, dry_run: true });
    expect(tuned.changed.length).toBeGreaterThan(3);
    for (const c of tuned.changed) expect(c.property, `${c.node} ${c.property}`).toMatch(/colou?r|tint/);
  });

  it("refuses a node create_vfx did not make and an unknown parameter", async () => {
    await session.ok("open_scene", { path: "res://fx/world.tscn" });
    await rejected(session, "set_vfx_params", { path: "Box", params: { scale: 2 } }, "invalid_params");
    const unknown = await rejected(session, "set_vfx_params", { path: "Explosion", params: { speed: 2 } }, "invalid_params");
    expect(JSON.stringify(unknown)).toContain("intensity");
  });
});

describe("renderer fallbacks", () => {
  for (const renderer of ["mobile", "gl_compatibility"]) {
    describe(renderer, () => {
      let session: ToolSession;

      beforeAll(async () => {
        session = await ToolSession.start((dir) => {
          writeWorlds(dir);
          const file = path.join(dir, "project.godot");
          const current = fs.readFileSync(file, "utf8");
          fs.writeFileSync(
            file,
            /renderer\/rendering_method=/.test(current)
              ? current.replace(/renderer\/rendering_method="[^"]*"/, `renderer/rendering_method="${renderer}"`)
              : `${current}\n[rendering]\n\nrenderer/rendering_method="${renderer}"\n`,
          );
        });
      });

      afterAll(async () => {
        await session?.stop();
      });

      it("replaces the FogVolume of fog_bank with particles", async () => {
        await session.ok("open_scene", { path: "res://fx/world.tscn" });
        const fog = await session.ok<VfxMade>("create_vfx", { recipe: "fog_bank", as_scene: false });
        expect(fog.fallback?.length).toBeGreaterThan(0);
        expect(fog.nodes.some((n) => n.type === "FogVolume")).toBe(false);
        expect(fog.nodes.some((n) => n.type.includes("Particles3D"))).toBe(true);
      });

      it("leaves out what the renderer cannot draw, and the templates still compile", async () => {
        const explosion = await session.ok<VfxMade>("create_vfx", { recipe: "explosion", as_scene: false, position: [3, 0, 0] });
        const decal = explosion.nodes.some((n) => n.type === "Decal");
        expect(decal).toBe(renderer !== "gl_compatibility");
        const edges = await session.ok<TemplateMade>("create_shader_from_template", { template: "edge_outline", path: "res://t/edge.gdshader" });
        expect(edges.notes.join(" ")).toMatch(/only silhouettes/);
        expect((await session.ok<Validated>("validate_shader", { path: edges.shader })).valid).toBe(true);
        for (const template of ["water_stylized", "force_field", "soft_particle_additive", "distortion"]) {
          const made = await session.ok<TemplateMade>("create_shader_from_template", { template, path: `res://t/${template}.gdshader` });
          expect((await session.ok<Validated>("validate_shader", { path: made.shader })).valid, template).toBe(true);
        }
      });
    });
  }
});
