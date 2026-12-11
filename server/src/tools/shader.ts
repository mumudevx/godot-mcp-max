import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Shader tools: shader files (create, read, edit with a compile check) and
 * the shader materials of nodes (assign, set and read parameters).
 */

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const shaderPath = (what: string): z.ZodString =>
  z.string().min(1).describe(`${what} (res:// path of a .gdshader file, or a path relative to res://).`);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const CHECK =
  "Every result checks the shader by compiling it in the editor (headless editors too): valid (null for a " +
  ".gdshaderinc, which is not compiled alone), checked, errors [{line, message, file?, include_line?}] (file " +
  "and include_line when the error is in an included file), shader_type, and uniforms [{name, type, " +
  "value_type, hint?, group?, default, array_size?, instance?, global?, line, file?}]. The shader is written " +
  "even when it does not compile.";

const MATERIAL_TARGETS =
  "target names where the material is: material (CanvasItem, FogVolume), material_override or " +
  "material_overlay (3D geometry), surface_<n> (a MeshInstance3D surface override), process_material " +
  "(GPUParticles2D/3D), or a property path to a material such as \"mesh:material\".";

const replacement = z.object({
  old_text: z.string().min(1).describe("Exact text to find, including indentation."),
  new_text: z.string().describe("Text to put in its place."),
  replace_all: z.boolean().optional().describe("Replace every match instead of requiring exactly one. Default false."),
});

const lineEdit = z.object({
  start_line: z.number().int().describe("First line to replace (1-based)."),
  end_line: z.number().int().describe("Last line to replace, inclusive; start_line - 1 inserts before start_line."),
  text: z.string().describe("Replacement lines (\"\" deletes the range; a trailing newline is optional)."),
});

export const createShader = defineTool({
  name: "create_shader",
  toolset: "shader",
  status: "stable",
  title: "Create a shader file",
  description:
    "Writes a new .gdshader file from content, or from a template: shader_type (spatial, canvas_item, " +
    "particles, sky, fog; default spatial) and template (default blank). Templates: spatial: blank, " +
    "unshaded, basic_lit, rim_light, dissolve, vertex_wave; canvas_item: blank, unshaded, basic_lit, outline, " +
    "flash, scroll; particles: blank, basic, orbit; sky: blank, gradient, sun_disk; fog: blank, " +
    "uniform_density, height_falloff. A .gdshaderinc include needs content. An existing file is " +
    "already_exists unless overwrite is true. Result: {path, uid, created, overwritten, template?, revision} " +
    "plus the check fields. " +
    CHECK,
  input: z.object({
    path: z.string().min(1).describe("Shader to create (res:// path of a .gdshader or .gdshaderinc file)."),
    content: z.string().optional().describe("The whole shader text. Leave out to use a template."),
    shader_type: z.enum(["spatial", "canvas_item", "particles", "sky", "fog"]).optional().describe("Template shader type. Default spatial."),
    template: z.string().min(1).optional().describe("Template name for shader_type. Default blank."),
    overwrite: z.boolean().default(false).describe("Replace an existing file. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_shader"),
});

export const readShader = defineTool({
  name: "read_shader",
  toolset: "shader",
  status: "stable",
  title: "Read a shader file",
  description:
    "Returns lines of a .gdshader or .gdshaderinc file as they are on disk, like read_script, with its " +
    "includes [{include, path, line, exists}] and the check fields. revision is a hash of the whole file; pass " +
    "it to edit_shader as expected_revision. Result: {path, content, start_line, end_line, total_lines, " +
    "truncated, revision, includes} plus the check fields. " +
    CHECK,
  input: z.object({
    path: shaderPath("Shader to read"),
    start_line: z.number().int().min(1).default(1).describe("First line to return (1-based). Default 1."),
    max_lines: z.number().int().min(1).max(5000).default(500).describe("Maximum lines to return (1 to 5000, default 500)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("read_shader"),
});

export const editShader = defineTool({
  name: "edit_shader",
  toolset: "shader",
  status: "stable",
  title: "Edit a shader file",
  description:
    "Changes a shader file with exactly one of replacements, line_edits or content, with the rules of " +
    "edit_script: all or nothing, nothing outside the replaced text changes, line endings and the final " +
    "newline are kept, atomic write, expected_revision refuses a file that changed. A shader the editor has " +
    "loaded takes the new code when the call returns, so materials using it in open scenes show the new " +
    "shader (loaded_shader_updated). Result: {path, changes, lines_before, lines_after, revision, unchanged?, " +
    "loaded_shader_updated} plus the check fields. " +
    CHECK,
  input: z.object({
    path: shaderPath("Shader to edit"),
    replacements: z.array(replacement).min(1).max(500).optional().describe("Exact text replacements, applied in order."),
    line_edits: z.array(lineEdit).min(1).max(500).optional().describe("Line range replacements."),
    content: z.string().optional().describe("The whole new shader text."),
    expected_revision: z.string().min(1).optional().describe("revision from read_shader; the edit is refused if the file changed."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("edit_shader"),
});

export const assignShaderMaterial = defineTool({
  name: "assign_shader_material",
  toolset: "shader",
  status: "stable",
  title: "Give a node a shader material",
  description:
    "Puts a ShaderMaterial with a shader on a node of the edited scene. " +
    MATERIAL_TARGETS +
    " Default target: material_override for 3D geometry, material for 2D nodes and fog volumes, " +
    "process_material for particles. A shader whose type does not fit the target (a canvas_item shader on " +
    "material_override) is refused, and so is a node without that target (data.targets lists the ones it " +
    "has). share false (default) makes a new material built into the scene; share true reuses a ShaderMaterial " +
    "with the same shader already used in the scene (shared: false in the result when there is none). params " +
    "sets uniform values as set_shader_param does. One undo step in the scene's history. Result: {path, " +
    "target, shader, material, shared, replaced (the previous material's {class, path?, shader?} or null), " +
    "params_set, warnings (numbers outside a hint_range, which are set as given), scene, unsaved, undo_action}.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().describe('Node, relative to the scene root ("." is the root).'),
    shader: shaderPath("Shader to use"),
    target: z.string().min(1).optional().describe("Where to put the material. Default depends on the node."),
    params: z.record(z.string(), z.unknown()).optional().describe('Uniform values, for example {"color": "red"}.'),
    share: z.boolean().default(false).describe("Reuse a material with this shader from the scene. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("assign_shader_material"),
});

const ADDRESSING =
  "Address the material with path (a node) and optional target (default: the first ShaderMaterial on the " +
  "node, including its mesh's surface materials), or with resource (a ShaderMaterial file). " +
  MATERIAL_TARGETS;

export const setShaderParam = defineTool({
  name: "set_shader_param",
  toolset: "shader",
  status: "stable",
  title: "Set shader uniforms",
  description:
    "Sets one uniform (param + value) or several (params) of a ShaderMaterial, all or nothing. " +
    ADDRESSING +
    " Values are parsed for the uniform's type: colours (\"red\", \"#ff0000\", [1, 0, 0]) for source_color " +
    "uniforms, [x, y, z] or \"Vector3(1, 2, 3)\" for vectors, numbers, booleans, a res:// texture path for " +
    "samplers; null resets a uniform to the shader's default. An unknown uniform is not_found with close " +
    "names; instance and global uniforms are refused naming where they are set. In the editor: one undo step " +
    "(in the scene's history for a material built into the scene; in the global history, saving the file, for " +
    "a material file). With game: true the value is set in the running game instead (not undoable, not " +
    "saved; errors as the runtime tools). Result: {material, changes: [{param, old_value, value, type, " +
    "reset?, unchanged?}], warnings} plus scene, unsaved, undo_action (material in a scene) or resource, " +
    "saved, undo_action (material file), or game: true. A number outside a uniform's hint_range is set as " +
    "given (the engine does not clamp it) and named in warnings. A value may be a new texture made inline, " +
    'for example {"$new": "NoiseTexture2D", "properties": {"noise": {"$new": "FastNoiseLite"}}}.',
  input: z.object({
    scene: sceneTarget,
    path: z.string().optional().describe("Node with the material (scene-relative; with game, a game node path)."),
    target: z.string().min(1).optional().describe("Where the material is on the node."),
    resource: z.string().min(1).optional().describe("A ShaderMaterial file instead of a node."),
    param: z.string().min(1).optional().describe("Uniform name."),
    value: z.unknown().optional().describe("New value for param."),
    params: z.record(z.string(), z.unknown()).optional().describe("Several uniforms at once."),
    game: z.boolean().default(false).describe("Set it in the running game. Default false."),
    instance: z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    if (args.param !== undefined && !("value" in args)) {
      throw new GodotError("invalid_params", "value is required with param (null resets the uniform to its default).");
    }
    return ctx.editor.call<Record<string, unknown>>("set_shader_param", args, { timeoutMs: 30_000 });
  },
});

export const getShaderParams = defineTool({
  name: "get_shader_params",
  toolset: "shader",
  status: "stable",
  title: "Read shader uniforms",
  description:
    "Lists the uniforms of a ShaderMaterial with their current values. " +
    ADDRESSING +
    " With game: true the values are read in the running game. Instance and global uniforms are not material " +
    "parameters and are left out (read_shader lists them). Result: {material, shader, params: [{name, type, " +
    "value_type, hint?, group?, value, default, changed, array_size?, line, file?}], game?}. default is null " +
    "when only a renderer knows it (a uniform without a written default in a headless editor).",
  input: z.object({
    scene: sceneTarget,
    path: z.string().optional().describe("Node with the material (scene-relative; with game, a game node path)."),
    target: z.string().min(1).optional().describe("Where the material is on the node."),
    resource: z.string().min(1).optional().describe("A ShaderMaterial file instead of a node."),
    game: z.boolean().default(false).describe("Read it in the running game. Default false."),
    instance: z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_shader_params", args, { timeoutMs: 30_000 }),
});

export const SHADER_TOOLS = [createShader, readShader, editShader, assignShaderMaterial, setShaderParam, getShaderParams];
