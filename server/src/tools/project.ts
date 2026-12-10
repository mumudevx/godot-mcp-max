import { z } from "zod";
import { defineTool } from "./manifest.js";

export const getProjectInfo = defineTool({
  name: "get_project_info",
  toolset: "core",
  status: "stable",
  title: "Get project info",
  description:
    "Returns an overview of the open Godot project: name, description, version, project_path (absolute), " +
    "godot_version (string, major, minor, patch, status), main_scene (res:// path or null; main_scene_uid holds " +
    "the raw uid:// value when the project stores one), features, rendering_method, viewport (width, height, " +
    "stretch_mode, stretch_aspect), autoloads (name, path, singleton), enabled_plugins and headless (true when " +
    "the editor runs without a window). Use it to orient yourself before working on a project.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (_args, ctx) => ctx.editor.call<Record<string, unknown>>("get_project_info", {}),
});

export const getProjectSettings = defineTool({
  name: "get_project_settings",
  toolset: "core",
  status: "stable",
  title: "Get project settings",
  description:
    "Reads project settings. With no arguments it returns every setting the project has set (stored in " +
    "project.godot or different from the engine default). prefix limits to a section such as " +
    "\"display/window\"; keys asks for exact names (always returned when they exist; unknown names are listed " +
    "in missing instead of failing). Set changed_only to false to include settings left at their defaults. " +
    "Result: {settings: {name: {value, type, default?, changed}}, total, truncated, missing?}, sorted by name. " +
    "Values that are not plain JSON use the value encoding (for example \"Vector2(1, 2)\" or " +
    "{\"$resource\": \"res://x.tres\", \"class\": \"...\"}); type is the Godot type name.",
  input: z.object({
    prefix: z.string().optional().describe('Only settings under this path, for example "display/window".'),
    keys: z.array(z.string().min(1)).max(2000).optional().describe('Exact setting names, for example ["application/config/name"].'),
    changed_only: z
      .boolean()
      .default(true)
      .describe("Only settings stored in project.godot or different from the engine default. Default true."),
    limit: z.number().int().min(1).max(2000).default(300).describe("Most settings to return (1 to 2000). Default 300."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_project_settings", args),
});

export const uidToProjectPath = defineTool({
  name: "uid_to_project_path",
  toolset: "core",
  status: "stable",
  title: "Resolve a UID to a path",
  description:
    "Resolves a Godot resource UID (uid://...) to the res:// path of the file that has it. Result: {uid, path}. " +
    "A malformed UID is invalid_params; a UID no file has is not_found.",
  input: z.object({
    uid: z.string().min(1).describe("The UID, for example uid://b8mcpmaxmain1."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("uid_to_project_path", args),
});

export const projectPathToUid = defineTool({
  name: "project_path_to_uid",
  toolset: "core",
  status: "stable",
  title: "Get the UID of a file",
  description:
    "Returns the UID (uid://...) of a project file. Result: {path, uid}. uid is null, with a reason, when the " +
    "file exists but Godot gives it no UID (for example plain text files). A missing file is not_found with " +
    "similar paths in data.suggestions.",
  input: z.object({
    path: z.string().min(1).describe("A res:// path, or a path relative to res://."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("project_path_to_uid", args),
});
