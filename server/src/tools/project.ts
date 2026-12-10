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
