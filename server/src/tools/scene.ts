import { z } from "zod";
import { defineTool } from "./manifest.js";

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe(
    "Scene to work on (res:// path). Default: the scene currently edited. A scene open in another tab is " +
      "switched to (scene_switched: true in the result); a scene that is not open is opened (scene_opened: true).",
  );

const scenePath = z.string().min(1).describe("A res:// path of a scene file, or a path relative to res://.");

const NODE_PATHS =
  "Node paths are relative to the scene root: \".\" (or \"\") is the root, \"Player/Sprite\" a descendant; a " +
  "leading root name is accepted (\"Main/Player\"), \"%Name\" finds a unique-name node, absolute /root/... paths " +
  "are refused, and a path that does not resolve is not_found with close node paths in data.suggestions.";

export const getSceneTree = defineTool({
  name: "get_scene_tree",
  toolset: "scene",
  status: "stable",
  title: "Get the scene tree",
  description:
    "Returns the node tree of an open scene as the editor has it, including unsaved changes. Result: {scene, " +
    "unsaved, root, total_nodes, returned_nodes, truncated}. A node is {name, type (engine class), path, script?, " +
    "instance? (scene file of an instanced sub-scene), inherits? (on the root of an inherited scene), groups? " +
    "(groups saved in the scene), unique_name? (true for %Name nodes), children, children_omitted? (children " +
    "left out by max_depth or max_nodes), instance_children? (child count of an instanced sub-scene, which is " +
    "not expanded unless its children are editable), properties?}. Nodes are listed breadth-first, so a small " +
    "max_nodes keeps the top of the tree. total_nodes counts every node below root. " +
    NODE_PATHS,
  input: z.object({
    scene: sceneTarget,
    root: z.string().default(".").describe('Node to start from. Default "." (the scene root).'),
    max_depth: z
      .number()
      .int()
      .min(1)
      .max(64)
      .default(8)
      .describe("Levels to list, counting the start node as 1 (1 to 64). Default 8."),
    max_nodes: z.number().int().min(1).max(5000).default(500).describe("Most nodes to return (1 to 5000). Default 500."),
    include_properties: z
      .array(z.string().min(1))
      .max(100)
      .optional()
      .describe('Properties to read on every node that has them, for example ["position", "visible"].'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_scene_tree", args),
});

export const getSceneFileContent = defineTool({
  name: "get_scene_file_content",
  toolset: "scene",
  status: "stable",
  title: "Read a scene file",
  description:
    "Returns the text of a .tscn or .escn file as it is on disk. Result: {path, content, size (bytes of the " +
    "file), lines (lines in content), truncated, format_version, uid?, open_with_unsaved_changes?}. A file " +
    "larger than max_bytes is cut at a line boundary. open_with_unsaved_changes is true when the scene is open " +
    "in the editor with changes that are not saved yet, so the file is behind the editor (use get_scene_tree " +
    "for the live state). Binary .scn files are invalid_params.",
  input: z.object({
    path: scenePath,
    max_bytes: z
      .number()
      .int()
      .min(1024)
      .max(2 * 1024 * 1024)
      .default(256 * 1024)
      .describe("Most bytes of content to return (1 KB to 2 MB). Default 256 KB."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_scene_file_content", args),
});

export const createScene = defineTool({
  name: "create_scene",
  toolset: "scene",
  status: "stable",
  title: "Create a scene",
  description:
    "Creates and saves a new .tscn scene and (by default) opens it in the editor. Give root_type, an " +
    "instantiable engine class that inherits Node (for example Node2D, Node3D, Control, CharacterBody2D), or " +
    "inherits, the path of a scene to create an inherited scene from. root_name defaults to the file name in " +
    "PascalCase. Missing folders are created; the file gets a UID and is known to the editor at once. An " +
    "existing file is already_exists unless overwrite is true. Paths inside .godot/, folders with .gdignore and " +
    "the godot-mcp-max addon are refused. An unknown, abstract, editor-only or non-Node class is invalid_params " +
    "with close class names in data.suggestions. Result: {path, uid, root: {name, type}, opened, overwritten}.",
  input: z.object({
    path: z.string().min(1).describe('Where to save the scene; must end in .tscn, for example "res://scenes/level.tscn".'),
    root_type: z.string().min(1).optional().describe('Engine class of the root node, for example "Node2D".'),
    inherits: z.string().min(1).optional().describe("Scene to inherit from (res:// path), instead of root_type."),
    root_name: z.string().min(1).optional().describe("Name of the root node. Default: the file name in PascalCase."),
    open: z.boolean().default(true).describe("Open the new scene in the editor. Default true."),
    overwrite: z.boolean().default(false).describe("Replace an existing file. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("create_scene", args),
});

export const openScene = defineTool({
  name: "open_scene",
  toolset: "scene",
  status: "stable",
  title: "Open a scene",
  description:
    "Opens a scene in the editor, or switches to its tab when it is already open, and returns once it is the " +
    "current edited scene. Result: {path, root: {name, type}, already_open, open_scenes (paths of all open " +
    "scenes), node_count}. A scene with missing dependencies or a broken file is invalid_params naming the " +
    "cause (missing files in data.missing_dependencies, engine errors in data.errors); no editor dialog is left open.",
  input: z.object({ path: scenePath }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("open_scene", args),
});

export const deleteScene = defineTool({
  name: "delete_scene",
  toolset: "scene",
  status: "stable",
  title: "Delete a scene",
  description:
    "Deletes a scene file: by default it goes to the system trash, with permanent: true it is deleted for " +
    "good. Refused unless force is true when the scene is the project's main scene or other files depend on it " +
    "(data.dependents lists them; project.godot counts when an autoload uses the scene), and when it is open " +
    "with unsaved changes. An open scene is closed first. If the trash is not available the file is kept and " +
    "an error says so. The editor's file system is updated. Result: {path, deleted: true, trashed, was_open, " +
    "dependents}.",
  input: z.object({
    path: scenePath,
    force: z.boolean().default(false).describe("Delete even if it is the main scene, has dependents or has unsaved changes. Default false."),
    permanent: z.boolean().default(false).describe("Delete without the system trash. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("delete_scene", args),
});

export const addSceneInstance = defineTool({
  name: "add_scene_instance",
  toolset: "scene",
  status: "stable",
  title: "Instance a scene",
  description:
    "Adds an instance of a scene file as a child of a node in the edited scene, as one undo step, and marks " +
    "the scene unsaved (save it with save_scene). name defaults to the instanced scene's root name and is made " +
    "unique among the siblings the way the editor does (Enemy, Enemy2, ...). properties sets properties on the " +
    "instance root, each parsed for the property's type (for example {\"position\": \"Vector2(10, 20)\"} or " +
    "[10, 20]); an unknown property or a value that does not parse fails the whole call with nothing changed. " +
    "Instancing a scene into itself, or into a scene it already contains, is refused. Result: {path, name, type, " +
    "instance, parent, index, scene, unsaved: true, undo_action}. " +
    NODE_PATHS,
  input: z.object({
    scene: sceneTarget,
    instance: z.string().min(1).describe("Scene file to instance (res:// path)."),
    parent: z.string().default(".").describe('Node to add the instance under. Default "." (the scene root).'),
    name: z.string().min(1).optional().describe("Name of the new node. Default: the instanced scene's root name."),
    properties: z
      .record(z.string(), z.unknown())
      .optional()
      .describe('Properties to set on the instance root, for example {"position": [100, 50]}.'),
    index: z.number().int().min(0).optional().describe("Position among the parent's children. Default: last."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("add_scene_instance", args),
});

export const saveScene = defineTool({
  name: "save_scene",
  toolset: "scene",
  status: "stable",
  title: "Save a scene",
  description:
    "Saves an open scene through the editor (no dialog), which clears its unsaved state. With save_as the scene " +
    "is saved to a new .tscn or .scn path and the editor tab follows it; an existing file there is " +
    "already_exists unless overwrite is true, and a path open in another tab is refused. A scene that was never " +
    "saved needs save_as. Result: {path, saved: true, was_unsaved, saved_as?}.",
  input: z.object({
    scene: sceneTarget,
    save_as: z.string().min(1).optional().describe('New path to save to, for example "res://scenes/level_copy.tscn".'),
    overwrite: z.boolean().default(false).describe("With save_as: replace an existing file. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("save_scene", args),
});

export const playScene = defineTool({
  name: "play_scene",
  toolset: "scene",
  status: "stable",
  title: "Play a scene",
  description:
    "Runs the game from the editor: mode \"main\" (default) plays the project's main scene, \"current\" the " +
    "scene being edited, \"custom\" the scene at path. Returns once the game has started and connected to the " +
    "editor, after watching its first second. If the editor setting run/auto_save/save_before_running is on " +
    "(the default), open scenes with unsaved changes are saved first and listed in saved_before_play; " +
    "otherwise they are not saved, the game runs the files on disk, and not_saved lists them. A running game is " +
    "already_playing unless restart is true. Result: {playing, mode, scene, pid?, restarted, saved_before_play, " +
    "not_saved?, exited_early? (the game ended within the first second), stopped_at_error? (the game hit a script " +
    "error and is paused in the debugger), errors? (errors and warnings the game reported: {kind, message, file?, " +
    "line?}; an error sent in the last frames before the game quits can be missing)}.",
  input: z.object({
    mode: z.enum(["main", "current", "custom"]).default("main").describe('Which scene to play. Default "main".'),
    path: z.string().min(1).optional().describe('Scene to play with mode "custom" (res:// path).'),
    restart: z.boolean().default(false).describe("Stop a running game first instead of failing. Default false."),
    timeout_seconds: z
      .number()
      .int()
      .min(1)
      .max(120)
      .default(30)
      .describe("How long to wait for the game to start (1 to 120). Default 30."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("play_scene", args, { timeoutMs: (args.timeout_seconds + 30) * 1000 }),
});

export const stopScene = defineTool({
  name: "stop_scene",
  toolset: "scene",
  status: "stable",
  title: "Stop the game",
  description:
    "Stops the game started from the editor and returns once its process has ended. Not playing is not an " +
    "error. Result: {was_playing, stopped: true}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (_args, ctx) => ctx.editor.call<Record<string, unknown>>("stop_scene", {}),
});

export const getSceneExports = defineTool({
  name: "get_scene_exports",
  toolset: "scene",
  status: "stable",
  title: "Get a scene's exported variables",
  description:
    "Lists the @export variables of every scripted node in a scene file, without opening or running it (read " +
    "from the saved file, not from unsaved editor changes). Result: {path, nodes: [{path, type, script, exports: " +
    "[{name, type, hint?, hint_string?, value, default, overridden, group?}]}]}. value is the value in this " +
    "scene, default the script's default, overridden true when this scene file sets it. group is the export " +
    "category, group and subgroup joined with \"/\". Values use the value encoding (for example " +
    "\"Color(1, 0, 0, 1)\" or {\"$resource\": \"res://x.tres\", \"class\": \"...\"}).",
  input: z.object({ path: scenePath }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_scene_exports", args),
});

export const SCENE_TOOLS = [
  getSceneTree,
  getSceneFileContent,
  createScene,
  openScene,
  deleteScene,
  addSceneInstance,
  saveScene,
  playScene,
  stopScene,
  getSceneExports,
];
