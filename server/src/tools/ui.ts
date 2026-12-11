import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Theme and UI tools. A theme file follows the file-resource rules: the
 * editor's loaded copy is shared by every open scene that uses it, and each
 * edit is one step in the editor's global undo history that saves the file.
 * A per-control override (theme_override_*) and the control tools are
 * scene edits: one step in the scene's history.
 */

const handler =
  (method: string, timeoutMs?: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, timeoutMs ? { timeoutMs } : undefined);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const themeFile = z.string().min(1).describe("res:// path of a theme file (.tres).");
const controlPath = z.string().min(1).describe("Path of a Control in the scene, relative to the root.");
const typeName = z
  .string()
  .optional()
  .describe('A Control class ("Button") or a type variation ("HeaderLabel"). Not needed for an override.');

const STYLEBOX_FORMS =
  'A stylebox is {"type": "flat", "bg_color", "border_width"? (a number or {left, top, right, bottom}), ' +
  '"border_color"?, "corner_radius"? (a number, four numbers [top_left, top_right, bottom_right, bottom_left] or ' +
  '{top_left, ...}), "corner_detail"?, "content_margin"? (number or sides), "expand_margin"?, "shadow_color"?, ' +
  '"shadow_size"?, "shadow_offset"?, "anti_aliasing"?, "skew"?, "draw_center"?, "border_blend"?}, {"type": ' +
  '"texture", "texture", "texture_margin"?, "region"?, "axis_stretch"?: {horizontal?, vertical?: stretch | tile | ' +
  'tile_fit}, "modulate"?, "draw_center"?, "content_margin"?, "expand_margin"?}, {"type": "line", "color"?, ' +
  '"thickness"?, "vertical"?, "grow_begin"?, "grow_end"?, "content_margin"?}, {"type": "empty", "content_margin"?}, ' +
  'the res:// path of a saved StyleBox, or {"copy_from": {"type"?, "name"}, ...changes} (a copy of the theme\'s or ' +
  "the default theme's stylebox, or for an override the one the control uses now).";

const SETTER_RESULT =
  "Pass theme (a theme file) or path (a Control: a per-control override, theme_override_*). On a theme file, a " +
  "name the type does not have in the default theme is accepted for a type variation (declare a new one with " +
  "base_type) or with allow_new; otherwise refused with the type's names. remove: true (or an item's remove) " +
  "takes the item out. Result: {theme | path, changes: [{type, name, old_value, value, unchanged?}], saved?, " +
  "used_by_open_scenes?, variations?} plus undo_action. A theme file edit is one step in the editor's global " +
  "history and saved at once; open scenes show it without reopening. An override is one step in the scene's " +
  "history. A call that fails changes nothing.";

const itemsList = (value: z.ZodTypeAny) =>
  z
    .array(z.object({ type: z.string().optional(), name: z.string().min(1), value: value.optional(), remove: z.boolean().optional() }))
    .min(1)
    .max(200)
    .optional()
    .describe("Several items in one call (one undo step).");

function setter(name: string, title: string, what: string, value: z.ZodTypeAny, extra: Record<string, z.ZodTypeAny> = {}) {
  return defineTool({
    name,
    toolset: "ui",
    status: "stable",
    title,
    description: `${what} ${SETTER_RESULT}`,
    input: z.object({
      scene: sceneTarget,
      theme: themeFile.optional(),
      path: controlPath.optional(),
      type: typeName,
      name: z.string().min(1).optional().describe("Item name, for example font_color."),
      value: value.optional(),
      items: itemsList(value),
      remove: z.boolean().optional(),
      allow_new: z.boolean().optional().describe("Accept a name the type does not have."),
      base_type: z.string().min(1).optional().describe("Theme file: declare type a variation of this type."),
      ...extra,
    }),
    minGodot: "4.5",
    usesEditor: true,
    handler: handler(name),
  });
}

const colorValue = z.unknown().describe('A colour: "#rrggbb", "#rrggbbaa", a name ("white"), [r, g, b, a?] (0-1) or {r, g, b, a?}.');

export const setThemeColor = setter("set_theme_color", "Set a theme colour", "Sets theme colours (font_color, ...).", colorValue);
export const setThemeConstant = setter(
  "set_theme_constant",
  "Set a theme constant",
  "Sets theme constants (separation, margin_left, outline_size, ...): whole numbers.",
  z.number().int(),
);
export const setThemeFontSize = setter(
  "set_theme_font_size",
  "Set a theme font size",
  "Sets theme font sizes (font_size, ...) in pixels.",
  z.number().int().min(1),
);
export const setThemeStylebox = setter(
  "set_theme_stylebox",
  "Set a theme stylebox",
  `Sets theme styleboxes (normal, hover, pressed, panel, ...). ${STYLEBOX_FORMS} states sets several names of one type at once. Each change lists the stylebox's class and properties.`,
  z.unknown(),
  {
    states: z
      .record(z.string(), z.unknown())
      .optional()
      .describe('{"normal": stylebox, "hover": stylebox, "pressed": ..., "disabled": ..., "focus": ...}; null removes one.'),
  },
);

export const createTheme = defineTool({
  name: "create_theme",
  toolset: "ui",
  status: "stable",
  title: "Create a theme",
  description:
    "Writes a new Theme file, optionally from a preset (dark or light: flat styleboxes and matching colours for " +
    "Button, Panel, PanelContainer, LineEdit, Label and the containers' spacing; values in the UI wiki page), " +
    'with items in the setters\' forms ({"<Type>": {"<name>": value}} per kind) and type variations ' +
    '({"HeaderLabel": "Label"}). assign_to puts it on a Control (one step in the scene\'s history); ' +
    "set_as_project_theme sets gui/theme/custom (the game uses it at once; the editor after a restart). Writing " +
    "the file has no undo; an existing file needs overwrite. Result: {path, uid, created, overwritten, types, " +
    "items: {colors: n, ...}, assigned_to?, project_theme?: {setting, value, old_value, note}} plus the edit fields " +
    "of assign_to.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).describe("res:// path of the new theme (.tres)."),
    preset: z.enum(["dark", "light"]).optional(),
    base_font: z.string().min(1).optional().describe("res:// path of a font file: the theme's default font."),
    base_font_size: z.number().int().min(1).max(4096).optional(),
    base_scale: z.number().positive().optional(),
    variations: z.record(z.string(), z.string()).optional().describe('{"<new type>": "<base type>"}.'),
    colors: z.record(z.string(), z.record(z.string(), z.unknown())).optional(),
    constants: z.record(z.string(), z.record(z.string(), z.number().int())).optional(),
    font_sizes: z.record(z.string(), z.record(z.string(), z.number().int().min(1))).optional(),
    fonts: z.record(z.string(), z.record(z.string(), z.string())).optional(),
    icons: z.record(z.string(), z.record(z.string(), z.string())).optional(),
    styleboxes: z.record(z.string(), z.record(z.string(), z.unknown())).optional(),
    allow_new: z.boolean().optional().describe("Accept item names a class does not have."),
    assign_to: controlPath.optional().describe("A Control in the scene to give the theme to."),
    set_as_project_theme: z.boolean().optional(),
    overwrite: z.boolean().optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_theme"),
});

export const getThemeInfo = defineTool({
  name: "get_theme_info",
  toolset: "ui",
  status: "stable",
  title: "Describe a theme or a control's theme values",
  description:
    "With theme (default: the project theme): {theme, default_font, default_font_size, default_base_scale, " +
    "types: [{type, base_type?, colors, constants, fonts, font_sizes, icons, styleboxes: {name: {class, " +
    "...properties}}, defaults? (include_default)}], used_by: [{scene, path} | {project_setting}]}. With path (a " +
    "Control): what it uses and where each value comes from: {path, class, theme_type_variation, types (lookup " +
    "order), theme_owners, project_theme, items: [{kind, name, value, source: override | theme <file> on <node> | " +
    "project theme | default theme}]} (default-theme values only with include_default). Read only.",
  input: z.object({
    scene: sceneTarget,
    theme: themeFile.optional(),
    path: controlPath.optional(),
    type: z.string().min(1).optional().describe("Theme file: only this type."),
    kind: z.enum(["colors", "constants", "fonts", "font_sizes", "icons", "styleboxes"]).optional().describe("Control: only this kind."),
    include_default: z.boolean().optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_theme_info"),
});

const sides = z.record(z.string(), z.number()).describe("{left?, top?, right?, bottom?}");
const vec2 = z.array(z.number()).length(2);

export const setupControl = defineTool({
  name: "setup_control",
  toolset: "ui",
  status: "stable",
  title: "Set up a Control",
  description:
    "Sets a Control's layout, size flags, focus, mouse filter, tooltip, theme, overrides, container settings and " +
    "properties in one undo step. preset works like set_anchor_preset (resize_mode, margin). Under a Container " +
    "parent, preset, anchors, offsets, position and size are skipped with a warning (the container places its " +
    "children); use size_flags and min_size there. container sets the control's own container settings by plain " +
    "names: BoxContainer separation, alignment (begin | center | end); GridContainer columns, h_separation, " +
    "v_separation; MarginContainer margins (a number or sides); FlowContainer h_separation, v_separation, " +
    "alignment, vertical, reverse_fill; SplitContainer separation, split_offset, vertical; CenterContainer " +
    "use_top_left; ScrollContainer follow_focus. Result: {path, class, changes: [{property, old_value, value}], " +
    "rect: {position, size, global_position} (after layout), anchors, offsets, warnings, focus?: {mode, " +
    "neighbors, next, previous} (resolved scene paths)} plus the edit fields.",
  input: z.object({
    scene: sceneTarget,
    path: controlPath,
    preset: z
      .enum([
        "top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top", "center_right",
        "center_bottom", "center", "left_wide", "top_wide", "right_wide", "bottom_wide", "vcenter_wide",
        "hcenter_wide", "full_rect",
      ])
      .optional(),
    resize_mode: z.enum(["minsize", "keep_width", "keep_height", "keep_size"]).optional(),
    margin: z.number().int().optional().describe("Pixels from the parent's edges, with preset."),
    anchors: sides.optional().describe("{left?, top?, right?, bottom?} from 0 to 1."),
    offsets: sides.optional(),
    position: vec2.optional(),
    size: vec2.optional(),
    min_size: vec2.optional().describe("custom_minimum_size."),
    size_flags: z
      .object({
        horizontal: z.union([z.string(), z.array(z.string())]).optional(),
        vertical: z.union([z.string(), z.array(z.string())]).optional(),
        stretch_ratio: z.number().positive().optional(),
      })
      .optional()
      .describe("Flags: fill, expand, shrink_begin, shrink_center, shrink_end."),
    grow: z
      .object({ horizontal: z.enum(["begin", "end", "both"]).optional(), vertical: z.enum(["begin", "end", "both"]).optional() })
      .optional(),
    pivot: z.union([vec2, z.literal("center")]).optional(),
    focus: z
      .object({
        mode: z.enum(["none", "click", "all"]).optional(),
        neighbors: z.record(z.string(), z.string().nullable()).optional().describe("{left?, top?, right?, bottom?}: scene paths of Controls."),
        next: z.string().nullable().optional(),
        previous: z.string().nullable().optional(),
      })
      .optional(),
    mouse_filter: z.enum(["stop", "pass", "ignore"]).optional(),
    tooltip: z.string().optional(),
    theme: z.string().min(1).nullable().optional().describe("A theme file, or null to remove the control's theme."),
    theme_type_variation: z.string().optional(),
    overrides: z
      .record(z.string(), z.record(z.string(), z.unknown()))
      .optional()
      .describe('{"colors"?: {"font_color": ...}, "constants"?, "font_sizes"?, "fonts"?, "icons"?, "styleboxes"?}; null removes one.'),
    container: z.record(z.string(), z.unknown()).optional(),
    properties: z.record(z.string(), z.unknown()).optional().describe('Other properties of the control, for example {"text": "Start"}.'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_control"),
});

export const addVirtualJoystick = defineTool({
  name: "add_virtual_joystick",
  toolset: "ui",
  status: "stable",
  title: "Add an on-screen joystick",
  description:
    "Adds a touch joystick that presses input map actions with a strength (Input.get_vector and " +
    "get_action_strength read it). implementation auto (default) uses Godot's VirtualJoystick node where the " +
    "engine has it (4.7+; it reacts to touches, or to the mouse when input_devices/pointing/" +
    "emulate_touch_from_mouse is on), else script: a Control with a script written to script_path (default " +
    "res://ui/virtual_joystick.gd; it takes touches and the mouse; an existing different file needs overwrite). " +
    "The parent defaults to the scene's first CanvasLayer, the root when it is a plain Control, or a new " +
    "CanvasLayer TouchControls. Placed with preset (default bottom_left) margin pixels from the edges, or at " +
    "position. Result: {path, class, implementation, mode, created_files, actions, rect: {position, size, " +
    "global_position}, center (the stick's centre in the editor's layout, at the project viewport size; a " +
    "preset anchors to the window edges, so in a game whose window has another shape read global_position and " +
    "size with get_game_node_properties), radius, warnings, script?, " +
    "canvas_layer?} plus the edit fields (one undo step; a written script file stays).",
  input: z.object({
    scene: sceneTarget,
    parent: z.string().min(1).optional(),
    name: z.string().min(1).optional(),
    implementation: z.enum(["auto", "builtin", "script"]).optional(),
    mode: z.enum(["fixed", "dynamic", "following"]).optional(),
    actions: z
      .object({ left: z.string().optional(), right: z.string().optional(), up: z.string().optional(), down: z.string().optional() })
      .optional()
      .describe("Input map actions (default ui_left, ui_right, ui_up, ui_down); each must exist."),
    preset: z
      .enum(["top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top", "center_right", "center_bottom", "center"])
      .optional(),
    margin: z.number().optional().describe("Pixels from the edges (default 32)."),
    position: vec2.optional().describe("Top-left corner instead of a preset."),
    size: z.number().min(20).max(1000).optional().describe("Diameter of the joystick in pixels (default 160)."),
    area_size: vec2.optional().describe("Size of the touch area (default the joystick's size); larger suits dynamic mode."),
    deadzone: z.number().min(0).max(0.99).optional().describe("Fraction of the radius that presses nothing (default 0.2)."),
    clamp_zone: z.number().min(0.1).max(2).optional().describe("How far the stick moves, as a fraction of the radius (default 1)."),
    visibility: z.enum(["always", "touchscreen_only", "when_touched"]).optional(),
    colors: z.object({ base: z.unknown().optional(), tip: z.unknown().optional() }).optional(),
    textures: z.object({ base: z.string().optional(), tip: z.string().optional() }).optional(),
    script_path: z.string().min(1).optional(),
    overwrite: z.boolean().optional(),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_virtual_joystick"),
});

export const UI_TOOLS = [
  createTheme,
  setThemeColor,
  setThemeConstant,
  setThemeFontSize,
  setThemeStylebox,
  getThemeInfo,
  setupControl,
  addVirtualJoystick,
];
