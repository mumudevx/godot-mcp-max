import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";
import { libraryDir, readRecipes, readTemplates } from "./vfx-catalogue.js";

/**
 * Shader and VFX library tools: a catalogue of shader templates and effect
 * recipes kept as data files in the addon (addons/godot_mcp_max/vfx/), and
 * tools that write them into a project as plain shaders, materials and
 * scenes that need nothing from the addon at run time. The list tools read
 * the files directly and work without an editor.
 */

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene (res:// path). Default: the edited scene; another is switched to or opened.");

const EDIT_RESULT =
  "The scene part is one undo step (scene, unsaved, undo_action in the result); files written stay on undo. A failed call changes nothing.";

const RENDERERS =
  "renderers says for forward_plus, mobile and compatibility whether it works: yes, no, or partial " +
  "(renderer_notes says what differs).";

const matches = (query: string | undefined, ...fields: string[]): boolean => {
  if (!query) return true;
  const haystack = fields.join(" ").toLowerCase();
  return query
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean)
    .every((word) => haystack.includes(word));
};

const library = (ctx: ToolContext): string => libraryDir(ctx.editor ? () => ctx.editor.projectDir() : undefined);

/** find_tools keywords: the names, titles and categories of the bundled library's entries. */
const libraryWords = (read: (dir: string) => Array<{ name: string; title: string; category: string }>) => (): string[] => {
  try {
    return read(libraryDir(undefined)).flatMap((entry) => [entry.name, entry.title, entry.category]);
  } catch {
    return [];
  }
};

export const TEMPLATE_CATEGORIES = ["surface", "stylized", "fx", "water", "canvas_2d", "post"] as const;
export const RECIPE_CATEGORIES = ["impact", "fire", "magic", "weather", "ambient", "2d"] as const;
export const POST_EFFECTS = [
  "vignette",
  "chromatic_aberration",
  "film_grain",
  "pixelate",
  "color_grade",
  "crt",
  "blur",
  "edge_outline",
  "underwater",
] as const;

export const listShaderTemplates = defineTool({
  name: "list_shader_templates",
  toolset: "vfx",
  status: "stable",
  title: "List shader templates",
  keywords: libraryWords(readTemplates),
  description:
    "Lists the shader library: ready shaders for surfaces (triplanar, detail_blend, emissive_pulse, vertex_wind), " +
    "stylized looks (toon, outline, fresnel_rim, matcap), effects (dissolve, hologram, force_field, energy_scroll, " +
    "hit_flash, distortion, soft_particle_additive, ...), water, 2D sprites (outline_2d, flash_2d, dissolve_2d, " +
    "wave_2d, shine_2d, palette_swap_2d, shadow_2d) and full-screen post effects. Filter by category, for (3d, 2d " +
    "or post) and query (words in the name, title or description). Each template lists its params [{name, type, " +
    "hint?, default, range?, description, texture? (a texture made for you)}], needs, works_with (node kinds) and " +
    `renderers. ${RENDERERS} Works without an editor. Use create_shader_from_template to write one into the ` +
    "project, add_post_process for the post effects. Result: {templates: [{name, title, category, shader_type, " +
    "for, description, params, needs, renderers, renderer_notes?, fallback?, works_with, slot?, post_method?}], " +
    "total, library}.",
  input: z.object({
    category: z.enum(TEMPLATE_CATEGORIES).optional().describe("Only this category."),
    for: z.enum(["3d", "2d", "post"]).optional().describe("Only templates for 3D meshes, 2D nodes, or the full screen."),
    query: z.string().min(1).max(200).optional().describe("Words that must all appear in the name, title or description."),
  }),
  minGodot: "4.5",
  handler: async (args, ctx) => {
    const dir = library(ctx);
    const templates = readTemplates(dir).filter(
      (t) =>
        (!args.category || t.category === args.category) &&
        (!args.for || t.for === args.for) &&
        matches(args.query, t.name, t.title, t.description, t.category),
    );
    return { templates, total: templates.length, library: dir };
  },
});

export const createShaderFromTemplate = defineTool({
  name: "create_shader_from_template",
  toolset: "vfx",
  status: "stable",
  title: "Create a shader from the library",
  keywords: libraryWords(readTemplates),
  description:
    "Writes a library shader template into the project as a plain, commented .gdshader (default " +
    "res://shaders/<template>.gdshader) that needs nothing from the addon at run time. params sets initial " +
    "values (colours, numbers, vectors as in set_shader_param); a name the template does not have is refused " +
    "with the list of its parameters. material_path also saves a ShaderMaterial .tres; assign_to puts a new " +
    "material on a node: {node, surface?, slot?: override (material_override, the surface override with surface, " +
    "or material for 2D; the default) | overlay (material_overlay) | next_pass (added as the next pass of the " +
    "node's own material; the outline template's default)}. Without a material, params become the shader's " +
    "defaults. Textures a template needs (noise, gradients, a matcap) are made by code and saved next to the " +
    "shader as small .tres files. A template that cannot work on the project's renderer is replaced by its " +
    "fallback (fallback says which) or refused. An existing shader or material file is refused unless overwrite. " +
    EDIT_RESULT +
    " Result: {template, shader, material?, assigned?: {node, slot, target}, params: {name: value}, created: " +
    "[files], renderer: {method, name}, fallback?, notes, warnings, valid, scene, unsaved, undo_action}.",
  input: z.object({
    scene: sceneTarget,
    template: z.string().min(1).describe("Template name (list_shader_templates)."),
    path: z.string().min(1).optional().describe("Where to save the .gdshader. Default res://shaders/<template>.gdshader."),
    params: z.record(z.string(), z.unknown()).optional().describe('Initial parameter values, for example {"tint": "#ff8800", "speed": 2}.'),
    material_path: z.string().min(1).optional().describe("Also save a ShaderMaterial here (.tres)."),
    assign_to: z
      .union([
        z.string().min(1),
        z.object({
          node: z.string().min(1).describe("Node, relative to the scene root."),
          surface: z.number().int().min(0).optional().describe("Surface index of a MeshInstance3D."),
          slot: z.enum(["override", "overlay", "next_pass"]).optional().describe("Where the material goes."),
        }),
      ])
      .optional()
      .describe("A node (path) or {node, surface?, slot?} to give the material to."),
    overwrite: z.boolean().default(false).describe("Replace existing shader and material files. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("create_shader_from_template", args, { timeoutMs: 60_000 }),
});

export const addPostProcess = defineTool({
  name: "add_post_process",
  toolset: "vfx",
  status: "stable",
  title: "Add a full-screen post effect",
  description:
    "Adds a full-screen effect to the scene: vignette, chromatic_aberration, film_grain, pixelate, color_grade " +
    "(lift, gamma, gain, saturation, tint), crt, blur, edge_outline (depth and normal edges, 3D) or underwater. " +
    "Effects stack under one PostProcess node: screen effects are a CanvasLayer with a full-screen ColorRect and " +
    "a screen-reading shader (method canvas_layer, every renderer), drawn in the order of their layer numbers, " +
    "each over what the layers below left; edge_outline is a full-screen quad in 3D reading depth (method " +
    "screen_quad). order sets the layer number (default: 100 plus the effect's place in the order edge_outline, " +
    "underwater, blur, pixelate, chromatic_aberration, color_grade, crt, vignette, film_grain). The canvas " +
    "layers are saved hidden so they do not cover the editor's 2D view; res://vfx/post_process.gd (written " +
    "once) shows them when the game runs, so judge them in the game (get_game_screenshot). An effect already " +
    "in the stack is refused unless replace. enabled false adds it turned off (its ColorRect hidden). Change " +
    "its values later with set_shader_param on material_node. " +
    EDIT_RESULT +
    " Result: {effect, path, material_node, method, shader, params, enabled, stack: [{name, path, effect, " +
    "method, layer?, enabled}], created, renderer, notes, warnings, replaced?, scene, unsaved, undo_action}.",
  input: z.object({
    scene: sceneTarget,
    effect: z.enum(POST_EFFECTS).describe("The effect."),
    params: z.record(z.string(), z.unknown()).optional().describe('Parameter values, for example {"strength": 0.4}.'),
    name: z.string().min(1).optional().describe("Node name. Default: the effect's name in PascalCase."),
    parent: z.string().min(1).optional().describe('Node that holds the PostProcess node. Default "." (the root).'),
    order: z.number().int().min(-128).max(128).optional().describe("CanvasLayer layer number (draw order)."),
    enabled: z.boolean().optional().describe("Add it turned on (default) or off."),
    replace: z.boolean().optional().describe("Replace the effect if the stack has it. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("add_post_process", args, { timeoutMs: 60_000 }),
});

export const listVfxRecipes = defineTool({
  name: "list_vfx_recipes",
  toolset: "vfx",
  status: "stable",
  title: "List VFX recipes",
  keywords: libraryWords(readRecipes),
  description:
    "Lists the effect recipes create_vfx builds: impact (explosion, hit_spark, muzzle_flash, dust_puff, " +
    "shockwave), fire (campfire, torch, fire_trail), magic (aura, portal, heal, pickup_sparkle, energy_orb, " +
    "lightning_flash), weather (rain, snow, fog_bank), ambient (dust_motes, fireflies, falling_leaves, god_rays) " +
    "and 2D (hit_spark_2d, explosion_2d, dust_2d, sparkle_2d, rain_2d, snow_2d, confetti_2d). Each is several " +
    "layers (particles, lights, meshes with library shaders) that read as one effect. Filter by category, for " +
    `(3d or 2d) and query. ${RENDERERS} Works without an editor. Result: {recipes: [{name, title, category, ` +
    "dimension, description, one_shot, duration, parts: [{name, kind, role, shader?, optional?}], params: " +
    "[{name, type, default, description}], renderers, renderer_notes?, palette}], total, library}.",
  input: z.object({
    category: z.enum(RECIPE_CATEGORIES).optional().describe("Only this category."),
    for: z.enum(["3d", "2d"]).optional().describe("Only 3D or 2D effects."),
    query: z.string().min(1).max(200).optional().describe("Words that must all appear in the name, title or description."),
  }),
  minGodot: "4.5",
  handler: async (args, ctx) => {
    const dir = library(ctx);
    const recipes = readRecipes(dir).filter(
      (r) =>
        (!args.category || r.category === args.category) &&
        (!args.for || r.dimension === args.for) &&
        matches(args.query, r.name, r.title, r.description, r.category),
    );
    return { recipes, total: recipes.length, library: dir };
  },
});

const vfxParams = z
  .record(z.string(), z.unknown())
  .describe(
    "scale (size factor), color (new main colour: every layer turns by the same hue step) or colors (the palette " +
      "in order), intensity (brightness factor), duration (seconds), amount (particle count factor), plus the " +
      'recipe\'s own (list_vfx_recipes), for example {"scale": 2, "color": "#40a0ff"}.',
  );

export const createVfx = defineTool({
  name: "create_vfx",
  toolset: "vfx",
  status: "stable",
  title: "Add an effect from the library",
  keywords: libraryWords(readRecipes),
  description:
    "Builds a recipe (list_vfx_recipes) into the scene: particle systems, lights, meshes with library shaders and " +
    "an AnimationPlayer for values over the effect's life, under a root with a small controller script " +
    "(res://vfx/vfx_effect.gd: play(), stop(), the finished signal, autoplay, auto_free; copied once). By default " +
    "(as_scene) the effect is saved as its own scene res://vfx/<name>.tscn and an instance is added under parent " +
    "(scene_path picks the file; an existing file is refused unless overwrite); as_scene false adds the nodes to " +
    "the scene itself. One-shot effects are saved still (emitters off, lights dark) and start on play(); the " +
    "placed copy waits for play() unless autoplay is true, while copies spawned from the effect scene play at " +
    "once and free themselves. Looping effects play when the scene starts. Layers a renderer cannot draw " +
    "(FogVolume outside Forward+, decals and particle trails in Compatibility) are replaced or left out (fallback " +
    "lists them). Look at it with capture_time_sequence on path. " +
    EDIT_RESULT +
    " Result: {recipe, path, effect_scene? (the effect's own scene file), nodes: [{path, type, role}], created: " +
    "[files], params, duration, one_shot, autoplay, play (how to start it from code), renderer, fallback?, notes, " +
    "warnings, scene, unsaved, undo_action}.",
  input: z.object({
    scene: sceneTarget,
    recipe: z.string().min(1).describe("Recipe name (list_vfx_recipes)."),
    name: z.string().min(1).optional().describe("Node name. Default: the recipe's name in PascalCase."),
    parent: z.string().min(1).optional().describe('Parent node. Default "." (the root).'),
    position: z.unknown().optional().describe("Position: [x, y, z] in metres (3D) or [x, y] in pixels (2D)."),
    params: vfxParams.optional(),
    as_scene: z.boolean().optional().describe("Save the effect as its own scene and add an instance (default true)."),
    scene_path: z.string().min(1).optional().describe("With as_scene: the scene file. Default res://vfx/<name>.tscn."),
    autoplay: z.boolean().optional().describe("Play when the scene starts. Default: true for looping effects, false for one-shots."),
    overwrite: z.boolean().default(false).describe("Replace an existing effect scene file. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("create_vfx", args, { timeoutMs: 90_000 }),
});

export const setVfxParams = defineTool({
  name: "set_vfx_params",
  toolset: "vfx",
  status: "stable",
  title: "Tune an effect as a whole",
  description:
    "Changes the parameters of an effect create_vfx made, across every layer together: scale resizes particle " +
    "sizes, speeds and emission shapes, light ranges and mesh sizes; color or colors recolour particles, lights " +
    "and shader colours; intensity changes light energy, glow and additive particles; duration retimes " +
    "lifetimes and the animation; amount changes particle counts. A parameter set to null goes back to its " +
    "default. The effect is rebuilt in memory with the old and the new parameters and only values that differ " +
    "change; a value changed by hand is kept, and reported in conflicts when the new parameters would change it. " +
    "An effect saved as its own scene (the create_vfx default) is changed in its file: the editor opens that " +
    "scene, makes the change as one step of its history, saves it and comes back, so every instance changes " +
    "(result file, saved: true, and scene names the effect scene); an effect built into the scene is one step " +
    "of the scene's history. dry_run reports the changes without making them. Result: {path, recipe, changed: " +
    "[{node, property, old_value, value}], conflicts: [{node, property, value, tool_value, wanted}], added, " +
    "removed, params, dry_run, file?, saved?, notes?} plus the edit fields.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).describe("The effect's root node (made by create_vfx), relative to the scene root."),
    params: vfxParams,
    dry_run: z.boolean().optional().describe("Only report what would change. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("set_vfx_params", args, { timeoutMs: 90_000 }),
});

export const VFX_TOOLS = [listShaderTemplates, createShaderFromTemplate, addPostProcess, listVfxRecipes, createVfx, setVfxParams];
