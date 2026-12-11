import fs from "node:fs";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { defineTool, type ToolContext } from "./manifest.js";
import { imageMimeType, imageResult, type RichResult } from "./results.js";

/**
 * Resource tools: read, create and edit resource files (.tres, .res,
 * .material), previews and the import of assets. They work on the editor's
 * loaded copy of a resource, the one open scenes share.
 */

const handler =
  (method: string, timeoutMs?: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, timeoutMs ? { timeoutMs } : {});

const resourcePath = (what: string): z.ZodString =>
  z.string().min(1).describe(`${what} (res:// path, or a path relative to res://).`);

const PROPERTY_PATHS =
  "Property paths are those of update_property: \"albedo_color\", \"albedo_color:a\", and a path through a " +
  "built-in sub-resource continues on it (\"gradient:colors\", \"surface_0/material:roughness\"). Values are " +
  "parsed for the property's type and hint: numbers, booleans, enum names, colours (\"red\", \"#ff0000\", " +
  "[1, 0, 0]), vectors, resources by res:// path or new ones inline ({\"$new\": \"Gradient\", \"properties\": " +
  "{...}}, nested up to 4 levels), null to clear.";

export const readResource = defineTool({
  name: "read_resource",
  toolset: "resource",
  status: "stable",
  title: "Read a resource file",
  description:
    "Reads a resource file (.tres, .res, .material, .gdshader, an imported asset such as a .png or .glb) " +
    "through the editor's loaded copy, so changes not yet saved are visible (unsaved: true when the loaded copy " +
    "differs from the file). properties are as in get_node_properties: only changed ones by default " +
    "(changed_only), or exactly names. sub_resources lists the resources it holds: built-in ones with their " +
    "changed properties, expanded depth levels deep (1 to 4); resources of other files by path. used_by lists " +
    "up to 50 project files (scenes, resources, shaders) that depend on it. Scenes are refused (use " +
    "get_scene_tree) and scripts too (read_script). Result: {path, uid, type, script?, script_class?, " +
    "properties, total, truncated, sub_resources: [{property, class, path? | properties, sub_resources?}], " +
    "used_by, imported, unsaved}.",
  input: z.object({
    path: resourcePath("Resource file to read"),
    names: z.array(z.string().min(1)).max(200).optional().describe("Read exactly these properties (paths allowed)."),
    changed_only: z.boolean().default(true).describe("Only properties that differ from their default. Default true."),
    depth: z.number().int().min(0).max(4).default(1).describe("How deep to expand built-in sub-resources (0 to 4, default 1)."),
    limit: z.number().int().min(1).max(1000).default(200).describe("Maximum properties to return (1 to 1000, default 200)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("read_resource"),
});

export const createResource = defineTool({
  name: "create_resource",
  toolset: "resource",
  status: "stable",
  title: "Create a resource file",
  description:
    "Creates a resource of an engine class (StandardMaterial3D, Gradient, Curve, Environment, ...) or of a " +
    "project class_name that extends Resource, sets properties, and saves it. A path without an extension gets " +
    ".tres (text); .res is binary; the extension must be one Godot can save that class as. Abstract classes " +
    "and classes that are not resources are invalid_params with close class names; scenes, scripts and " +
    "shaders have their own tools. An existing file is already_exists unless overwrite is true; when the file " +
    "is replaced, open scenes that use it see the new values. Result: {path, uid, type, created: true, " +
    "overwritten}. " +
    PROPERTY_PATHS,
  input: z.object({
    path: resourcePath("Resource file to create"),
    type: z.string().min(1).describe("Resource class: an engine class or a project class_name."),
    properties: z.record(z.string(), z.unknown()).optional().describe('Initial values, for example {"albedo_color": "red"}.'),
    overwrite: z.boolean().default(false).describe("Replace an existing file. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_resource"),
});

export const editResource = defineTool({
  name: "edit_resource",
  toolset: "resource",
  status: "stable",
  title: "Change a resource file",
  description:
    "Sets one property (property + value) or several (properties: {path: value}, all or nothing) of a " +
    "resource file, on the editor's loaded copy: every open scene that uses the resource shows the change at " +
    "once (used_by_open_scenes lists them). The change is one step of the editor's global undo history (not a " +
    "scene's); with save (default true) the file is written, and undo and redo write it again. With save " +
    "false the change stays in the editor until the resource is saved (for example by saving a scene that " +
    "uses it). Imported assets (a .png texture, a .glb) are refused with a hint about their import settings, " +
    "scenes and scripts are refused naming their tools, and a path through a resource saved in another file " +
    "is refused naming that file. A call that fails changes nothing. Result: {path, changes: [{property, " +
    "old_value, value, type, unchanged?}], saved, used_by_open_scenes, undo_action (null when nothing " +
    "changed)}. " +
    PROPERTY_PATHS,
  input: z.object({
    path: resourcePath("Resource file to change"),
    property: z.string().min(1).optional().describe('Property path, for example "albedo_color" or "gradient:colors".'),
    value: z.unknown().optional().describe("New value for property."),
    properties: z.record(z.string(), z.unknown()).optional().describe("Several properties at once."),
    save: z.boolean().default(true).describe("Write the file. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("edit_resource"),
});

/** Reads the PNG the editor wrote and returns it with the result. */
async function withImage(result: Record<string, unknown>): Promise<RichResult> {
  const file = typeof result.absolute_path === "string" ? result.absolute_path : null;
  const { absolute_path: _absolute, ...structured } = result;
  if (!file) throw new GodotError("internal", "The editor did not say where it wrote the preview.");
  const bytes = await fs.promises.readFile(file);
  return imageResult(structured, bytes, imageMimeType(file));
}

export const getResourcePreview = defineTool({
  name: "get_resource_preview",
  toolset: "resource",
  status: "stable",
  title: "Preview a resource",
  description:
    "Returns the editor's thumbnail of a resource as an image: a texture's own pixels (source: \"texture\"), or " +
    "the preview the editor renders for materials, meshes, gradients and other visual resources (source: " +
    "\"editor_preview\", of the loaded copy so unsaved changes show). Scaled down so the longer side is at most " +
    "size (default 256, max 1024); never scaled up, so editor previews are usually 128 or 256 pixels. Needs a " +
    "windowed editor: a headless one makes no previews (headless_editor). A type without previews (a plain " +
    "data resource such as a custom Resource class, a scene not saved in a windowed editor) is invalid_params. Result: image plus " +
    "{path (the PNG written), width, height, original_width, original_height, resource, type, source}.",
  input: z.object({
    path: resourcePath("Resource to preview"),
    size: z.number().int().min(1).max(1024).default(256).describe("Longest side in pixels (1 to 1024, default 256)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    withImage(await ctx.editor.call<Record<string, unknown>>("get_resource_preview", args, { timeoutMs: 60_000 })),
});

export const waitForImport = defineTool({
  name: "wait_for_import",
  toolset: "resource",
  status: "stable",
  title: "Wait for assets to import",
  description:
    "Waits until the editor has imported files that were copied or changed outside it (images, models, " +
    "audio, fonts) and reports each one. With rescan (default true) the editor scans the project for changes " +
    "first. paths names the files; without it, every file imported during the wait and every importable file " +
    "not imported yet. States: imported (type is the resource type), failed (error is what the importer " +
    "logged), pending (still waiting when the time ran out), not_found, not_importable (a file Godot loads " +
    "without importing, such as a .tres). A timeout is a normal result with done: false. Result: {done, " +
    "files: [{path, state, type?, error?}], waited_ms}.",
  input: z.object({
    paths: z.array(z.string().min(1)).max(500).optional().describe("Files to wait for. Default: everything pending."),
    timeout_ms: z
      .number()
      .int()
      .min(0)
      .max(300_000)
      .default(30_000)
      .describe("Longest wait in milliseconds (0 to 300000, default 30000)."),
    rescan: z.boolean().default(true).describe("Scan the project for changed files first. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("wait_for_import", args, { timeoutMs: args.timeout_ms + 30_000 }),
});

export const RESOURCE_TOOLS = [readResource, createResource, editResource, getResourcePreview, waitForImport];
