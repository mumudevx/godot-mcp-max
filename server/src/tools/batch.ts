import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Batch and refactoring tools: find nodes and signal connections in the open
 * scene or across the project, change or add many nodes in one undo step,
 * find what refers to a node or a scene, and set a property across many scene
 * files. Project-wide reads parse the files as text: nothing is opened,
 * loaded or run.
 */

const PROJECT_TIMEOUT_MS = 120_000;

const handler =
  (method: string, timeoutMs?: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, timeoutMs === undefined ? {} : { timeoutMs });

const readScene = z
  .string()
  .min(1)
  .optional()
  .describe(
    "Scene to read (res:// path). Default: the scene currently edited. A scene open in a tab is read live (unsaved " +
      "changes included) without switching to it; any other scene is read from its file.",
  );

const editScene = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to edit (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const project = z
  .boolean()
  .optional()
  .describe("true: every scene file of the project, read as text (unsaved changes of open scenes are not seen).");

const limit = (dflt: number): z.ZodOptional<z.ZodNumber> =>
  z.number().int().min(1).max(10000).optional().describe(`Most entries to return (default ${dflt}); total and truncated tell when more matched.`);

const WHERE =
  'where: {"<property>": value} (equal) or {"<property>": {"op": "eq"|"ne"|"gt"|"lt"|"contains"|"is_null"|"not_null", ' +
  '"value"}}; property paths such as "position:x" or "theme_override_font_sizes/font_size" work. ';

const where = z.record(z.string(), z.unknown()).optional().describe(`Property conditions. ${WHERE}`);

const selector = z
  .object({
    type: z.string().min(1).optional(),
    group: z.string().min(1).optional(),
    name_pattern: z.string().min(1).optional(),
    root: z.string().min(1).optional(),
    where: z.record(z.string(), z.unknown()).optional(),
    exact: z.boolean().optional(),
  })
  .strict();

const EDIT_RESULT =
  "The whole call is one undo step and the result carries scene, unsaved and undo_action (null when nothing changed). " +
  "A call that fails changes nothing.";

export const findNodesByType = defineTool({
  name: "find_nodes_by_type",
  toolset: "batch",
  status: "stable",
  title: "Find nodes by type",
  description:
    "Lists nodes of a class (subclasses included unless exact; a script class_name works too, matching nodes whose " +
    "script is that class or extends it) in the open scene, another scene, or every scene of the project " +
    "(project: true, read from the files without opening them). Filters: root (a subtree), in_group, has_script, " +
    "where. " +
    WHERE +
    "Result: {nodes: [{scene, path, type, script?, instance_of?, matched?}], total, truncated, scenes_searched, " +
    "unknown_values? (nodes whose where property is a script default the file does not store), unreadable?}. " +
    "Instanced scenes count as one node (their root); their inner nodes are found in their own scene file.",
  input: z.object({
    type: z.string().min(1).describe('A class ("Label", "Node2D") or a script class_name.'),
    exact: z.boolean().optional().describe("Only nodes of exactly this class. Default false (subclasses too)."),
    scene: readScene,
    project,
    root: z.string().min(1).optional().describe("Only nodes in this subtree (a node path; default the whole scene)."),
    where,
    in_group: z.string().min(1).optional().describe("Only nodes in this group."),
    has_script: z.boolean().optional().describe("true: only nodes with a script; false: only nodes without one."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("find_nodes_by_type", PROJECT_TIMEOUT_MS),
});

export const findSignalConnections = defineTool({
  name: "find_signal_connections",
  toolset: "batch",
  status: "stable",
  title: "Find signal connections",
  description:
    "Lists signal connections saved in a scene (or every scene with project: true) and, with include_code (default " +
    'true), connections made in scripts with signal.connect(...) or connect("signal", ...), each marked in_code with ' +
    "file, line and text. Filters: signal, source, target, method (exact). problems lists saved connections whose " +
    "target has no such method or whose source has no such signal (checked against the engine class and the script " +
    "text, including inherited scripts). Code connections are read as text: a signal or method named at run time " +
    "is not seen. Result: {connections: [{scene, source, signal, target, method, flags, binds?, source_type?, " +
    "in_code?, file?, line?, text?, source_path?}], total, truncated, problems, note?}.",
  input: z.object({
    scene: readScene,
    project,
    signal: z.string().min(1).optional().describe("Only this signal."),
    source: z.string().min(1).optional().describe("Only connections from this node path."),
    target: z.string().min(1).optional().describe("Only connections to this node path."),
    method: z.string().min(1).optional().describe("Only connections to this method."),
    include_code: z.boolean().optional().describe("Also list connect() calls in scripts. Default true."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("find_signal_connections", PROJECT_TIMEOUT_MS),
});

export const batchSetProperty = defineTool({
  name: "batch_set_property",
  toolset: "batch",
  status: "stable",
  title: "Set a property on many nodes",
  description:
    'Sets one property (property + value) or several (properties: {"name": value}) on many nodes of one scene. ' +
    "targets: a list of node paths, or a selector {type?, group?, name_pattern? (a glob on the node name), root?, " +
    "where?, exact?}. scale / offset (with property) multiply or add to the current number or vector instead of " +
    "replacing it. A node that does not have the property is skipped and listed with the reason; the call fails " +
    "only when no node has it. A selector that matches more than limit nodes (default 500) is refused. dry_run: " +
    "report what would change without changing anything. Result: {changed: [{path, changes: [{property, old_value, " +
    "value}]}], unchanged (nodes already at the value), skipped: [{path, reason}], matched, dry_run}. " +
    EDIT_RESULT,
  input: z.object({
    scene: editScene,
    targets: z.union([z.array(z.string().min(1)).min(1), selector]).describe("Node paths, or a selector object."),
    property: z.string().min(1).optional().describe('Property path, for example "modulate" or "position:x".'),
    value: z.unknown().optional().describe("The value (JSON form, as set_node_property takes it)."),
    properties: z.record(z.string(), z.unknown()).optional().describe("Several properties and values at once."),
    scale: z.unknown().optional().describe("Multiply the current value by this number (or vector)."),
    offset: z.unknown().optional().describe("Add this number (or vector) to the current value."),
    dry_run: z.boolean().optional().describe("Report the changes without making them. Default false."),
    limit: limit(500),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("batch_set_property"),
});

const nodeEntry = z
  .record(z.string(), z.unknown())
  .describe(
    "A node: {type | scene, name?, parent? (top-level entries only), properties?, groups?, script?, children?: [...]}.",
  );

export const batchAddNodes = defineTool({
  name: "batch_add_nodes",
  toolset: "batch",
  status: "stable",
  title: "Add many nodes",
  description:
    "Adds many nodes to one scene in one undo step. Either nodes: a list of node entries {type (a class or " +
    "class_name) | scene (a scene file to instance), name?, parent?, properties?, groups?, script?, children?} " +
    "(children nest; a later entry's parent may name a node made earlier in the call), or a generator: template " +
    "(one entry) with count, name_format (default \"<Name>{n}\"; {n} counts from 1, {i} from 0) and one layout: " +
    "grid {columns, spacing (number or vector), origin?}, line {from, to}, circle {center?, radius} or positions " +
    "[...] (2D or 3D from the template's class). parent: the default parent (default the root). Names that are " +
    "taken get a number, like the editor does. If any node cannot be made nothing is added and the error names " +
    "the entry (nodes[2].children[0].properties.size: ...). At most 1000 nodes a call. Result: {added: [{path, " +
    "type}], count}. " +
    EDIT_RESULT,
  input: z.object({
    scene: editScene,
    nodes: z.array(nodeEntry).min(1).optional().describe("The nodes to add (a tree per entry)."),
    parent: z.string().min(1).optional().describe('Default parent of top-level entries (default ".", the root).'),
    template: nodeEntry.optional().describe("With count: the node to repeat."),
    count: z.number().int().min(1).max(1000).optional().describe("With template: how many."),
    name_format: z.string().min(1).optional().describe('With template: names, for example "Coin{n}".'),
    grid: z.record(z.string(), z.unknown()).optional().describe("With template: {columns, spacing, origin?}."),
    line: z.record(z.string(), z.unknown()).optional().describe("With template: {from, to}, evenly spaced, ends included."),
    circle: z.record(z.string(), z.unknown()).optional().describe("With template: {center?, radius}."),
    positions: z.array(z.unknown()).optional().describe("With template: one position per node."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("batch_add_nodes"),
});

export const findNodeReferences = defineTool({
  name: "find_node_references",
  toolset: "batch",
  status: "stable",
  title: "Find what refers to a node",
  description:
    "Before deleting or renaming a node, lists what refers to it (and, with include_children (default true), to its " +
    "subtree) in the open scene: NodePath properties (node_path_property, remote_transform, tree_parameter), " +
    "animation tracks, saved signal connections (signal_source, signal_target), and script lines of the scene's " +
    "nodes that reach it by path ($Path, %Name, get_node(\"...\"), script_get_node / unique_name) or use one of its " +
    "groups by name (group_use). project: true also searches scenes that instance this scene and reach the node " +
    "through editable children, overrides, NodePaths or connections (kind instance_override for editable " +
    "children and overridden properties). References held inside the node's own subtree are left out (they go " +
    "with it). Result: {node, scene, references: [{kind, scene, from?, property?, target, file?, line?, text?}], " +
    "total, truncated, safe_to_delete (true only when nothing refers to it), note}. Paths built at run time are " +
    "not seen.",
  input: z.object({
    path: z.string().min(1).describe('The node, relative to the scene root ("." is the root).'),
    scene: z.string().min(1).optional().describe("An open scene to read (default the scene currently edited)."),
    project,
    include_children: z.boolean().optional().describe("Also references to nodes under it. Default true."),
    limit: limit(200),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("find_node_references", PROJECT_TIMEOUT_MS),
});

export const getSceneDependencies = defineTool({
  name: "get_scene_dependencies",
  toolset: "batch",
  status: "stable",
  title: "Get scene dependencies",
  description:
    "Lists the files a scene (or any resource or script) depends on, at every level (or up to depth), read from " +
    "the files without loading them: instanced and inherited scenes, scripts, textures, materials and other " +
    "external resources, and for scripts preload()/load()/\"res://\" literals, extends and class_name uses. Each " +
    "dependency has the chain that reaches it (via) and exists: false when the file is missing (also listed in " +
    "missing with the line). reverse: also what depends on it (dependents). include_builtin: list built-in " +
    "sub-resources too. Result: {path, dependencies: [{path, uid?, type, exists, kind, via, depth}], total, " +
    "truncated, missing: [{path, from, line}], by_type, dependents?: [{path, kind, via, depth, line}], note}.",
  input: z.object({
    scene: z.string().min(1).optional().describe("res:// or uid:// path of a scene, resource or script. Default: the open scene."),
    depth: z.number().int().min(0).max(64).optional().describe("Levels to follow (default all; 1 = direct only)."),
    reverse: z.boolean().optional().describe("Also list the files that depend on it. Default false."),
    include_builtin: z.boolean().optional().describe("Also list built-in sub-resources. Default false."),
    limit: limit(1000),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_scene_dependencies", PROJECT_TIMEOUT_MS),
});

export const crossSceneSetProperty = defineTool({
  name: "cross_scene_set_property",
  toolset: "batch",
  status: "stable",
  title: "Set a property across scenes",
  description:
    "Sets a property on matching nodes in many scene files (scenes: a list or a glob; default every scene), chosen " +
    "by type, group, name_pattern and where. dry_run defaults to true: look at the plan first, then call again " +
    "with dry_run: false (and confirm: true when more than 10 files would change). Files are edited as text (only " +
    "the property lines change; nothing is loaded or run). Rules: a node is changed in the file that defines it " +
    "(instanced and inherited nodes are changed in their own scene when it is among the scenes); overrides of the " +
    "same property in other scenes keep winning and are listed in overrides_left. A scene open with unsaved " +
    "changes is skipped (skipped_reason); an open scene without unsaved changes is written and reloaded. Only " +
    "plain values (numbers, strings, vectors, colours, ...) are written; script variables need a declared type. " +
    "File writes are not in the undo history: each change reports old_value to reverse it. Result: {dry_run, " +
    "files: [{scene, nodes: [{path, changes: [{property, old_value, value}]}], saved?, skipped_reason?}], " +
    "files_changed, nodes_changed, matched, overrides_left, reloaded_open_scenes?, open_scenes_not_reloaded?, undo}.",
  input: z.object({
    scenes: z.union([z.array(z.string().min(1)).min(1), z.string().min(1)]).optional().describe("Scene paths, or a glob such as \"levels/**/*.tscn\"."),
    type: z.string().min(1).optional().describe("Class or class_name of the nodes."),
    group: z.string().min(1).optional().describe("Group of the nodes."),
    name_pattern: z.string().min(1).optional().describe("Glob on node names."),
    where,
    exact: z.boolean().optional().describe("Type without subclasses."),
    property: z.string().min(1).optional().describe("Property name."),
    value: z.unknown().optional().describe("The value (JSON form)."),
    properties: z.record(z.string(), z.unknown()).optional().describe("Several properties at once."),
    dry_run: z.boolean().optional().describe("Default true: report without writing."),
    confirm: z.boolean().optional().describe("Needed with dry_run: false when more than 10 files change."),
    limit: limit(500),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("cross_scene_set_property", PROJECT_TIMEOUT_MS),
});

export const BATCH_TOOLS = [
  findNodesByType,
  findSignalConnections,
  batchSetProperty,
  batchAddNodes,
  findNodeReferences,
  getSceneDependencies,
  crossSceneSetProperty,
];
