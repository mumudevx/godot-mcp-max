import { z } from "zod";
import { presetsForAnalysis } from "../headless/export-presets.js";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Analysis tools: unused files, signal flow, scene complexity, script
 * references, circular dependencies and project statistics. They only read:
 * scenes, resources and scripts are parsed as text (nothing is loaded,
 * compiled or run, so @tool scripts do not run), and parsed files are cached
 * by modification time and size for the editor session.
 */

const TIMEOUT_MS = 120_000;

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs: TIMEOUT_MS });

/**
 * For tools whose roots include export presets: the server reads
 * export_presets.cfg (it is the one reader of that file, shared with the
 * export tools) and sends the presets' names, listed files and include
 * filters along as export_presets.
 */
const withExportPresets =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(
      method,
      { ...args, export_presets: presetsForAnalysis(ctx.editor.projectDir()) },
      { timeoutMs: TIMEOUT_MS },
    );

const globs = (what: string) =>
  z
    .union([z.string().min(1), z.array(z.string().min(1))])
    .optional()
    .describe(`${what}: globs relative to res:// such as "levels/**" or "**/*.png".`);

const limit = (dflt: number): z.ZodOptional<z.ZodNumber> =>
  z.number().int().min(1).max(10000).optional().describe(`Most entries to return (default ${dflt}); total and truncated tell when more matched.`);

const STATIC =
  "Static analysis: paths, signals and methods built at run time (string formatting, variables, call(), data " +
  "files) are not seen.";

export const findUnusedResources = defineTool({
  name: "find_unused_resources",
  toolset: "analysis",
  status: "stable",
  title: "Find unused resources",
  description:
    "Lists project files nothing uses: not reachable from the roots (main scene, autoloads, every res:// path in " +
    "project settings, export presets' listed files and include filters) through scenes, resources, scripts " +
    "(preload, load, \"res://\" strings, extends, class_name uses) and shader includes. Files reached only through " +
    "a string literal in a script are not unused; they are listed in referenced_only_by_text to check. The addons " +
    "folder is left out unless include names it. types: extensions (\"png\") or resource classes (\"Texture2D\"). " +
    "Result: {unused: [{path, type, size_bytes}], total, total_bytes, truncated, roots: [{path, from}], " +
    "referenced_only_by_text: [{path, file, line, text}], note}. " +
    STATIC +
    " Check before deleting.",
  input: z.object({
    types: z.array(z.string().min(1)).min(1).optional().describe("Only these extensions or resource classes."),
    include: globs("Only files matching"),
    exclude: globs("Leave out files matching"),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: withExportPresets("find_unused_resources"),
});

export const analyzeSignalFlow = defineTool({
  name: "analyze_signal_flow",
  toolset: "analysis",
  status: "stable",
  title: "Analyze signal flow",
  description:
    "Shows how signals travel in a scene (default the open one) or the whole project: for each signal, where it is " +
    "declared (a script, or the engine class of the source), where scripts emit it, and every connection (saved " +
    "in scenes and made in code). Filters: signal, node (a source or target path). problems: declared but never " +
    "emitted, emitted but never connected, connected to a missing method or from a missing signal, connected twice " +
    "(in the scene and again in code). graph: {nodes, edges} (script -emits-> signal -connects-> handler); " +
    "format: \"mermaid\" adds a flowchart. Result: {signals: [{signal, declared_in, emitted_in: [{file, line, " +
    "text}], connections}], total, truncated, problems, graph, mermaid?, note}. " +
    STATIC,
  input: z.object({
    scene: z.string().min(1).optional().describe("Scene to read (res:// path). Default: the open scene."),
    project: z.boolean().optional().describe("Every scene and script of the project."),
    signal: z.string().min(1).optional().describe("Only this signal."),
    node: z.string().min(1).optional().describe("Only connections from or to this node path."),
    format: z.enum(["json", "mermaid"]).optional().describe("mermaid: also return a Mermaid flowchart."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("analyze_signal_flow"),
});

export const analyzeSceneComplexity = defineTool({
  name: "analyze_scene_complexity",
  toolset: "analysis",
  status: "stable",
  title: "Analyze scene complexity",
  description:
    "Measures a scene file (default the open scene's file) and points out what may cost: node count, depth, " +
    "classes, scripts, instances, built-in and external resources, file size, the heaviest subtrees, and findings " +
    "{severity, what, where, suggestion, threshold} for very deep trees, many nodes, large built-in resources " +
    "(meshes or images stored in the .tscn), many or identical built-in materials, many shadow-casting lights, " +
    "large particle amounts, repeated identical subtrees that could be a scene, and physics bodies without a " +
    "collision shape child. thresholds overrides the defaults (max_depth 12, nodes 1000, built_in_bytes 65536, " +
    "built_in_materials 8, shadow_lights 4, particles_amount 5000, repeated_subtree_nodes 3, " +
    "repeated_subtree_count 3). project: true ranks every scene by node count instead. Reads the file: unsaved " +
    "changes of an open scene are not included.",
  input: z.object({
    scene: z.string().min(1).optional().describe("Scene file (res:// path). Default: the open scene."),
    project: z.boolean().optional().describe("Rank every scene of the project."),
    thresholds: z.record(z.string(), z.number()).optional().describe("Override thresholds by name."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("analyze_scene_complexity"),
});

export const findScriptReferences = defineTool({
  name: "find_script_references",
  toolset: "analysis",
  status: "stable",
  title: "Find script references",
  description:
    "Lists what uses a script (a res:// path or a class_name): scene nodes that have it (scene_node), resources " +
    "and sub-resources that use it (resource_script), scripts that extend it, preload or load it (or name its " +
    "path in a string), use its class_name (type_use), autoloads or project settings that point at it, and scripts " +
    "that use the autoload by its name (autoload, with file and line). " +
    "symbol: instead, where a function, signal, variable or constant of it is used (symbol_use): in the script, " +
    "in scripts that extend or name it, in scripts of scenes whose nodes have it, and in saved signal " +
    "connections. Result: {script, class_name?, symbol?, references: [{kind, file, line?, node?, text?}], total, " +
    "truncated, safe_to_delete, note}. " +
    STATIC,
  input: z.object({
    script: z.string().min(1).describe("res:// path, uid:// path or class_name of the script."),
    symbol: z.string().min(1).optional().describe("A member of the script to find uses of."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: withExportPresets("find_script_references"),
});

export const detectCircularDependencies = defineTool({
  name: "detect_circular_dependencies",
  toolset: "analysis",
  status: "stable",
  title: "Detect circular dependencies",
  description:
    "Finds cycles between files: scenes that instance or inherit each other (severity error: the engine refuses " +
    "to load them), scripts that extend each other (error) or preload each other (warning: Godot 4 allows most " +
    "such cycles), resources that refer to each other (warning), and mixed chains. scope: scenes, scripts, " +
    "resources or all (default). include / exclude limit the files. Each cycle lists files in order and the " +
    "edges {from, to, via, line}. Result: {cycles: [{kind, files, edges, severity, why}], total, truncated, " +
    "scope, note}. load() at run time and class_name uses are not followed.",
  input: z.object({
    scope: z.enum(["scenes", "scripts", "resources", "all"]).optional().describe("Which cycles. Default all."),
    include: globs("Only files matching"),
    exclude: globs("Leave out files matching"),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("detect_circular_dependencies"),
});

export const getProjectStatistics = defineTool({
  name: "get_project_statistics",
  toolset: "analysis",
  status: "stable",
  title: "Get project statistics",
  description:
    "Summarises the project: files by extension (count, bytes), scenes (count, nodes, largest), scripts (lines, " +
    "code and comment lines, functions, class_names, inner classes, largest, typed_ratio: typed declarations / " +
    "all variables and functions), resources by type, assets (textures, audio, models, bytes), the most used " +
    "node classes, autoloads, the project's input actions, addons (name, version, enabled, files, bytes) and " +
    "key settings (renderer, main scene, viewport, physics engines), with time_ms. The addons folder is counted " +
    "only under addons unless include names it. top: how many to list in each ranking (default 10); node_types " +
    "lists the top most used classes and node_types_total says how many distinct classes there are.",
  input: z.object({
    include: globs("Only files matching"),
    exclude: globs("Leave out files matching"),
    top: z.number().int().min(1).max(1000).optional().describe("Entries in each ranking (default 10)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_project_statistics"),
});

export const ANALYSIS_TOOLS = [
  findUnusedResources,
  analyzeSignalFlow,
  analyzeSceneComplexity,
  findScriptReferences,
  detectCircularDependencies,
  getProjectStatistics,
];
