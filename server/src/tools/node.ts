import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe(
    "Scene to work on (res:// path). Default: the scene currently edited. A scene open in another tab is " +
      "switched to (scene_switched: true in the result); a scene that is not open is opened (scene_opened: true).",
  );

const nodePath = (what: string): z.ZodString =>
  z.string().describe(`${what}, relative to the scene root ("." is the root).`);

const NODE_PATHS =
  "Node paths are relative to the scene root: \".\" is the root, \"Player/Sprite\" a descendant; a leading root " +
  "name is accepted, \"%Name\" finds a unique-name node, and a path that does not resolve is not_found with close " +
  "paths in data.suggestions. Results name nodes by their path after the edit.";

const EDIT_RESULT =
  "Every edit is one undo step in the scene's history (Ctrl+Z in the editor undoes it) and marks the scene " +
  "unsaved; the result carries scene, unsaved and undo_action. A call that fails changes nothing.";

const INSTANCE_RULES =
  "Nodes inside an instanced sub-scene can only be reached when the instance has editable children; their " +
  "properties, groups and signals can then be changed, but Godot refuses to delete, move or rename them, and " +
  "the same holds for nodes an inherited scene gets from its base scene.";

/** Forwards the validated arguments to the editor method of the same name. */
const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

export const addNode = defineTool({
  name: "add_node",
  toolset: "scene",
  status: "stable",
  title: "Add a node",
  description:
    "Creates a node in the edited scene. type is an engine class (Node2D, Sprite2D, MeshInstance3D, Button, ...) " +
    "or a global script class (class_name) of the project, which is created from its native base with the " +
    "script attached; unknown or abstract classes are invalid_params with close names in data.suggestions. name " +
    "defaults to the class name and is made unique among the siblings the way the editor does (Sprite2D, " +
    "Sprite2D2, ...). properties are set on the new node, each parsed for its property's type (enum names, " +
    "colours, vectors, resource paths). script attaches a script file. index places it among the siblings " +
    "(default last). A new Control gets the editor's default size of 40x40 unless properties set size. Result: " +
    "{path, name, type (engine class), parent, index, script?}. " +
    EDIT_RESULT +
    " " +
    NODE_PATHS,
  input: z.object({
    scene: sceneTarget,
    parent: nodePath("Parent node").default("."),
    type: z.string().min(1).describe('Class of the node, for example "Sprite2D" or a class_name such as "Enemy".'),
    name: z.string().min(1).optional().describe("Name of the new node. Default: the class name."),
    properties: z
      .record(z.string(), z.unknown())
      .optional()
      .describe('Properties to set, for example {"position": [10, 20], "modulate": "red"}.'),
    index: z.number().int().min(0).optional().describe("Position among the parent's children. Default: last."),
    script: z.string().min(1).optional().describe("Script file to attach (res:// path)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_node"),
});

export const deleteNode = defineTool({
  name: "delete_node",
  toolset: "scene",
  status: "stable",
  title: "Delete a node",
  description:
    "Deletes a node and its descendants from the edited scene. Undo puts the whole subtree back with its owners, " +
    "groups, signal connections in both directions and position among its siblings. The scene root cannot be " +
    "deleted. Result: {path, type, descendants (number of scene nodes below it), connections_removed (saved " +
    "signal connections that started or ended in the subtree)}. " +
    INSTANCE_RULES +
    " " +
    EDIT_RESULT,
  input: z.object({ scene: sceneTarget, path: nodePath("Node to delete") }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("delete_node"),
});

export const duplicateNode = defineTool({
  name: "duplicate_node",
  toolset: "scene",
  status: "stable",
  title: "Duplicate a node",
  description:
    "Copies a node with its descendants, groups, scripts and properties, as the editor's Duplicate does: " +
    "instanced sub-scenes stay instances (only their overrides are copied), signal connections between copied " +
    "nodes are re-targeted to the copies and connections to other nodes are copied as they are. The copy goes " +
    "right after the original unless parent or index say otherwise; its name defaults to the original's, made " +
    "unique (Enemy -> Enemy2). The scene root cannot be duplicated. Result: {path, name, source, descendants}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to duplicate"),
    name: z.string().min(1).optional().describe("Name of the copy. Default: the original's name, made unique."),
    parent: z.string().optional().describe("Parent of the copy. Default: the original's parent."),
    index: z.number().int().min(0).optional().describe("Position among the new parent's children. Default: right after the original."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("duplicate_node"),
});

export const moveNode = defineTool({
  name: "move_node",
  toolset: "scene",
  status: "stable",
  title: "Move or reorder a node",
  description:
    "Moves a node to another parent and/or position among its siblings (give parent, index or both). With " +
    "keep_global_transform (default true) a Node2D, Node3D or Control keeps its place in the world when the parent " +
    "changes. Moving a node into itself or a descendant is invalid_params; a sibling with the same name under " +
    "the new parent is already_exists. NodePath properties and animation tracks that point at the moved nodes " +
    "are updated in the same undo step, as the editor does; updated_references lists them and stale_references " +
    "the ones that could not be changed (inside resource files or imported animations). The scene root cannot be " +
    "moved. Result: {path, old_path, parent, index, kept_global_transform, updated_references, stale_references, " +
    "unchanged? (true when the node already was there; no undo step)}. " +
    INSTANCE_RULES +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to move"),
    parent: z.string().optional().describe("New parent node. Default: the current parent."),
    index: z.number().int().min(0).optional().describe("New position among the siblings. Default: last."),
    keep_global_transform: z.boolean().default(true).describe("Keep the global position, rotation and scale. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("move_node"),
});

export const renameNode = defineTool({
  name: "rename_node",
  toolset: "scene",
  status: "stable",
  title: "Rename a node",
  description:
    "Renames a node (the scene root too). The name may not be empty or contain . : @ / \" %. A sibling with " +
    "that name is already_exists; the tool never picks another name for you. NodePath properties and animation " +
    "tracks that point at the node or its descendants are updated in the same undo step (updated_references, " +
    "stale_references as in move_node). Result: {path, old_path, name, old_name, updated_references, " +
    "stale_references, unchanged? (same name; no undo step)}. " +
    INSTANCE_RULES +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to rename"),
    name: z.string().min(1).describe("New name."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("rename_node"),
});

export const updateProperty = defineTool({
  name: "update_property",
  toolset: "scene",
  status: "stable",
  title: "Set node properties",
  description:
    "Sets one property (property + value) or several (properties: {name: value}) on a node, all in one undo " +
    "step. Names may be indexed: \"position:x\", \"modulate:a\", and a path through a resource edits that resource " +
    "in place (\"mesh:size\", \"material_override:albedo_color\"). Values are parsed for the property's type and " +
    "hint: numbers, booleans, enum names (\"MODE_DISABLED\" or \"disabled\"), colours (\"red\", \"#ff0000\", [1, 0, 0]), " +
    "vectors ([1, 2] or \"Vector2(1, 2)\"), resources by res:// path or new ones inline ({\"$new\": \"BoxMesh\", " +
    "\"properties\": {\"size\": [1, 2, 1]}}, nested up to 4 levels), null to clear. An unknown property is " +
    "not_found with close names in data.suggestions; read-only properties are refused; name is set with " +
    "rename_node. Result: {path, changes: [{property, old_value, old_type, value, type, unchanged?}]}. A value " +
    "equal to the current one is reported with unchanged: true; when nothing changes there is no undo step " +
    "(undo_action null). " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to change"),
    property: z.string().min(1).optional().describe('Property name, may be indexed ("position:x").'),
    value: z.unknown().optional().describe("New value for property."),
    properties: z
      .record(z.string(), z.unknown())
      .optional()
      .describe('Several properties at once, for example {"position": [0, 0], "visible": false}.'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("update_property"),
});

export const getNodeProperties = defineTool({
  name: "get_node_properties",
  toolset: "scene",
  status: "stable",
  title: "Read node properties",
  description:
    "Reads the properties of a node as the Inspector shows them. By default only properties that differ from " +
    "the class or script default (changed_only); names reads exactly the given properties (indexed names and " +
    "hidden properties allowed); category limits to one Inspector section such as \"Node2D\", \"CanvasItem\" or " +
    "\"script\" (the script's exported variables). Result: {path, type, script?, properties: {name: {value, type, " +
    "default?, changed, category, hint?, hint_string?, options? (enum or flag names), read_only?}}, total, " +
    "truncated}. Values use the value encoding (for example \"Vector2(1, 2)\" or {\"$resource\": ..., \"class\": ...}).",
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to read"),
    names: z.array(z.string().min(1)).max(200).optional().describe("Exact property names to read."),
    changed_only: z.boolean().default(true).describe("Only properties that differ from their default. Default true."),
    category: z.string().min(1).optional().describe('Inspector section, for example "Node2D" or "script".'),
    limit: z.number().int().min(1).max(1000).default(200).describe("Most properties to return (1 to 1000). Default 200."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_node_properties"),
});

export const addResource = defineTool({
  name: "add_resource",
  toolset: "scene",
  status: "stable",
  title: "Put a resource on a node property",
  description:
    "Creates a resource and assigns it to a node property, or assigns a resource file. type is a Resource class " +
    "to create (BoxShape3D, CapsuleShape2D, StandardMaterial3D, BoxMesh, ...) with optional properties for it; " +
    "resource is a res:// file to load instead. property may be indexed (\"mesh:material\"). The class must be " +
    "instantiable and fit what the property accepts; otherwise invalid_params with data.compatible listing " +
    "classes that fit. Result: {path, property, resource: {class, path?}, replaced (the property held a resource " +
    "before)}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to change"),
    property: z.string().min(1).describe('Resource property, for example "shape", "mesh" or "material_override".'),
    type: z.string().min(1).optional().describe('Resource class to create, for example "BoxShape3D".'),
    properties: z
      .record(z.string(), z.unknown())
      .optional()
      .describe('Properties of the new resource, for example {"size": [2, 1, 2]}.'),
    resource: z.string().min(1).optional().describe("Resource file to assign instead of creating one (res:// path)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_resource"),
});

export const setAnchorPreset = defineTool({
  name: "set_anchor_preset",
  toolset: "scene",
  status: "stable",
  title: "Apply a Control layout preset",
  description:
    "Applies a layout preset to a Control as the editor's anchor menu does: anchors, offsets and grow " +
    "directions. resize_mode decides what size the Control keeps (minsize, keep_width, keep_height, keep_size) " +
    "and margin its distance from the anchors. Refused for nodes that are not Controls and for Controls inside a " +
    "Container, which lays out its children itself. Result: {path, preset, anchors: {left, top, right, bottom}, " +
    "offsets: {left, top, right, bottom}}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Control node"),
    preset: z.enum([
      "top_left",
      "top_right",
      "bottom_left",
      "bottom_right",
      "center_left",
      "center_top",
      "center_right",
      "center_bottom",
      "center",
      "left_wide",
      "top_wide",
      "right_wide",
      "bottom_wide",
      "vcenter_wide",
      "hcenter_wide",
      "full_rect",
    ]),
    resize_mode: z.enum(["minsize", "keep_width", "keep_height", "keep_size"]).default("minsize").describe('Default "minsize".'),
    margin: z.number().int().default(0).describe("Distance from the anchors in pixels. Default 0."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_anchor_preset"),
});

export const connectSignal = defineTool({
  name: "connect_signal",
  toolset: "scene",
  status: "stable",
  title: "Connect a signal",
  description:
    "Connects a signal of a node to a method of another (or the same) node, saved with the scene and shown in " +
    "the editor's Node dock. The signal must exist on source (close names in data.suggestions otherwise) and the " +
    "method on target's script or class unless allow_missing_method is true (then method_exists: false). flags: " +
    "deferred, one_shot, reference_counted. binds are extra values passed after the signal's arguments; unbinds " +
    "drops that many signal arguments. The same source, signal, target and method already connected is " +
    "already_exists. Result: {source, signal, target, method, flags, binds, unbinds, method_exists}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    source: nodePath("Node that emits the signal"),
    signal: z.string().min(1).describe('Signal name, for example "pressed" or "body_entered".'),
    target: nodePath("Node whose method is called"),
    method: z.string().min(1).describe('Method name, for example "_on_button_pressed".'),
    flags: z.array(z.enum(["deferred", "one_shot", "reference_counted"])).max(3).optional(),
    binds: z.array(z.unknown()).max(32).optional().describe("Extra arguments passed to the method."),
    unbinds: z.number().int().min(0).max(32).default(0).describe("Signal arguments to drop. Default 0."),
    allow_missing_method: z.boolean().default(false).describe("Connect even if the method does not exist yet. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("connect_signal"),
});

export const disconnectSignal = defineTool({
  name: "disconnect_signal",
  toolset: "scene",
  status: "stable",
  title: "Disconnect a signal",
  description:
    "Removes a saved signal connection. When there is no such connection the error is not_found with the " +
    "signal's existing connections in data.connections. Connections that come from an instanced or inherited " +
    "scene's own file are saved there and are refused here (data.defined_in names the file). Result: the " +
    "removed connection {source, signal, target, method, flags, binds, unbinds}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    source: nodePath("Node that emits the signal"),
    signal: z.string().min(1),
    target: nodePath("Node whose method is called"),
    method: z.string().min(1),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("disconnect_signal"),
});

export const getNodeGroups = defineTool({
  name: "get_node_groups",
  toolset: "scene",
  status: "stable",
  title: "Read a node's groups",
  description:
    "Lists the groups of a node. Result: {path, groups: [{name, source, global}]}. source is \"scene\" for groups " +
    "saved in this scene, \"instance\" for groups the node gets from its instanced scene's file and \"inherited\" " +
    "for groups from the base of an inherited scene; global is true for groups registered in the project's " +
    "global groups. Internal engine groups (names starting with \"_\") are left out.",
  input: z.object({ scene: sceneTarget, path: nodePath("Node to read") }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_node_groups"),
});

export const setNodeGroups = defineTool({
  name: "set_node_groups",
  toolset: "scene",
  status: "stable",
  title: "Change a node's groups",
  description:
    "Changes the groups of a node, saved with the scene: either groups (the complete new list) or add and/or " +
    "remove. Group names may not be empty, start or end with whitespace, or start with \"_\". Groups that come " +
    "from an instanced or inherited scene cannot be removed here; the call is refused naming them. Result: {path, " +
    "groups (as get_node_groups), added, removed}; nothing to change means no undo step (undo_action null). " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to change"),
    groups: z.array(z.string()).max(200).optional().describe("The complete new list of groups."),
    add: z.array(z.string()).max(200).optional().describe("Groups to add."),
    remove: z.array(z.string()).max(200).optional().describe("Groups to remove."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_node_groups"),
});

export const findNodesInGroup = defineTool({
  name: "find_nodes_in_group",
  toolset: "scene",
  status: "stable",
  title: "Find the nodes in a group",
  description:
    "Lists the nodes of the edited scene that are in a group, in tree order (breadth-first). Result: {group, " +
    "nodes: [{path, name, type}], total, truncated}. When no node is in the group the list is empty and " +
    "known_groups lists the groups the scene uses.",
  input: z.object({
    scene: sceneTarget,
    group: z.string().min(1).describe("Group name."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Most nodes to return (1 to 2000). Default 200."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("find_nodes_in_group"),
});

export const getEditorSelection = defineTool({
  name: "get_editor_selection",
  toolset: "scene",
  status: "stable",
  title: "Get the editor selection",
  description:
    "Returns the nodes selected in the editor's scene tree, in selection order. Result: {scene, nodes: [{path, " +
    "name, type}]}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_editor_selection"),
});

export const selectNodes = defineTool({
  name: "select_nodes",
  toolset: "scene",
  status: "stable",
  title: "Select nodes in the editor",
  description:
    "Selects nodes in the editor's scene tree, replacing the selection unless add is true, and (inspect, default " +
    "true) shows the first one in the Inspector. Selection is not an undo step and does not mark the scene " +
    "unsaved. Result: {selected: [paths], inspected: path or null}.",
  input: z.object({
    scene: sceneTarget,
    paths: z.array(z.string()).min(1).max(200).describe("Nodes to select."),
    inspect: z.boolean().default(true).describe("Show the first node in the Inspector. Default true."),
    add: z.boolean().default(false).describe("Add to the current selection instead of replacing it. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("select_nodes"),
});

export const clearEditorSelection = defineTool({
  name: "clear_editor_selection",
  toolset: "scene",
  status: "stable",
  title: "Clear the editor selection",
  description: "Deselects every node in the editor. Result: {cleared: <number of nodes that were selected>}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("clear_editor_selection"),
});

export const NODE_TOOLS = [
  addNode,
  deleteNode,
  duplicateNode,
  moveNode,
  renameNode,
  updateProperty,
  getNodeProperties,
  addResource,
  setAnchorPreset,
  connectSignal,
  disconnectSignal,
  getNodeGroups,
  setNodeGroups,
  findNodesInGroup,
  getEditorSelection,
  selectNodes,
  clearEditorSelection,
];
