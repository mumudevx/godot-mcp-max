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

export const setProjectSetting = defineTool({
  name: "set_project_setting",
  toolset: "core",
  status: "stable",
  title: "Set a project setting",
  description:
    "Changes one project setting, saves project.godot at once and refreshes the editor's Project Settings dialog, " +
    "so no restart of the editor is needed to see the value. Give exactly one of value and reset: true. An existing " +
    "setting keeps its type: value is parsed for that type, so a Vector2i setting takes \"Vector2i(1920, 1080)\" or " +
    "[1920, 1080], an enum setting takes one of its names (case-insensitive) or its number, a Color takes " +
    "\"#ff8000\", \"red\" or [1, 0.5, 0]. A name that does not exist creates a custom setting from the JSON value " +
    "(constructor strings such as \"Vector2(1, 2)\" become that type; {\"$string\": \"...\"} keeps text literally). " +
    "reset restores the engine default and removes the entry from project.godot; on a custom setting it deletes " +
    "the setting. autoload/* (use add_autoload and remove_autoload) and editor_plugins/* are refused. Result: " +
    "{name, old_value, old_type, value, type, default?, changed, saved, restart_required, unchanged?, removed?}; " +
    "old_value lets you revert. changed is true when the setting now differs from its default or is stored in " +
    "project.godot. restart_required is true for settings Godot only applies after a restart (for example the " +
    "renderer). A value equal to the current one returns unchanged: true without rewriting the file. Values use " +
    "the value encoding (see get_project_settings).",
  input: z
    .object({
      name: z.string().min(1).describe('Setting path, for example "display/window/size/viewport_width" or "my_game/difficulty".'),
      value: z
        .unknown()
        .optional()
        .describe('New value as JSON, for example 1600, "Vector2i(1920, 1080)", "#ff8000" or ["a", "b"].'),
      reset: z
        .boolean()
        .default(false)
        .describe("Restore the engine default (custom settings are deleted). Default false."),
    })
    .refine((args) => (args.value !== undefined && args.value !== null) !== args.reset, {
      message: "Pass exactly one of value and reset: true (null is not a setting value).",
    }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("set_project_setting", args),
});

export const addAutoload = defineTool({
  name: "add_autoload",
  toolset: "core",
  status: "stable",
  title: "Add an autoload",
  description:
    "Registers a script or scene as an autoload, saves project.godot and updates the editor at once: the " +
    "Autoload tab lists it, get_project_info returns it and scripts can use the singleton by name without an " +
    "editor restart. The new autoload goes last in the load order. path must be an existing .gd or .cs script " +
    "that extends Node, or a .tscn/.scn scene. name must be a valid identifier that is not an engine class, a " +
    "global script class, a built-in type, a global constant or a keyword. singleton (default true) makes it a " +
    "global variable. An autoload of the same name is already_exists unless replace is true, which keeps its " +
    "place in the order. No file is created or deleted. Result: {name, path, singleton, order (0-based position " +
    "in the load order), replaced}.",
  input: z.object({
    name: z
      .string()
      .min(1)
      .regex(/^[A-Za-z_][A-Za-z0-9_]*$/, "name must be an identifier: letters, digits and _, not starting with a digit")
      .describe('Autoload name, for example "GameState".'),
    path: z.string().min(1).describe("The script or scene: a res:// path or a path relative to res://."),
    singleton: z.boolean().default(true).describe("Register the global variable (Enable in the Autoload tab). Default true."),
    replace: z.boolean().default(false).describe("Replace an existing autoload of the same name. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("add_autoload", args),
});

export const removeAutoload = defineTool({
  name: "remove_autoload",
  toolset: "core",
  status: "stable",
  title: "Remove an autoload",
  description:
    "Removes an autoload, saves project.godot and updates the editor at once (Autoload tab, get_project_info, " +
    "script globals). The script or scene file is not deleted. Result: {name, path, singleton, removed: true}. " +
    "An unknown name is not_found with the existing autoload names in data.autoloads.",
  input: z.object({
    name: z.string().min(1).describe('Name of the autoload, for example "GameState".'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("remove_autoload", args),
});

const inputEvent = z.union([
  z.string().min(1),
  z
    .object({
      type: z.enum(["key", "mouse_button", "joypad_button", "joypad_motion"]),
      keycode: z.union([z.string(), z.number().int()]).optional(),
      physical_keycode: z.union([z.string(), z.number().int()]).optional(),
      key_label: z.union([z.string(), z.number().int()]).optional(),
      unicode: z.number().int().optional(),
      modifiers: z.array(z.string()).optional(),
      button: z.union([z.string(), z.number().int()]).optional(),
      double_click: z.boolean().optional(),
      axis: z.union([z.string(), z.number().int()]).optional(),
      axis_value: z.number().min(-1).max(1).optional(),
      device: z.number().int().optional(),
    })
    .passthrough(),
]);

const EVENT_FORMAT =
  'Events are shorthand strings or objects. Shorthand: "W" (keycode, what the Input Map dialog picks by default), ' +
  '"W - Physical" (physical key, for movement that should follow the key position on every layout), "W - Unicode" ' +
  '(key label), modifiers "Ctrl+S", "mouse_left" / "mouse_right" / "mouse_middle" / "mouse_wheel_up" ..., ' +
  '"joy_a" / "joy_start" ... (joypad buttons), "joy_left_x+" / "joy_left_y-" / "joy_trigger_right+" (joypad axes ' +
  'with direction). Objects: {type: key, keycode? | physical_keycode? | key_label?, modifiers?}, {type: ' +
  "mouse_button, button, modifiers?, double_click?}, {type: joypad_button, button}, {type: joypad_motion, axis, " +
  'axis_value}; device defaults to -1 (all devices). Results list events as objects with a text field (Godot\'s ' +
  'own name, for example "W - Physical").';

export const getInputActions = defineTool({
  name: "get_input_actions",
  toolset: "core",
  status: "stable",
  title: "List input map actions",
  description:
    "Lists the project's input map (Project Settings > Input Map): each action's name, deadzone and events. " +
    "The engine's built-in ui_* actions are left out unless include_builtin is true or the project overrides " +
    "them (overridden: true). With game: true the running game's InputMap is read instead (it differs from the " +
    "project after set_input_action with apply_to_game: false, or after the game changed it from code). " +
    EVENT_FORMAT +
    " Result: {actions: [{name, deadzone, builtin, overridden, events: [{type, text, ...}]}], total}.",
  input: z.object({
    filter: z.string().optional().describe("Only actions whose name contains this text (case-insensitive)."),
    include_builtin: z.boolean().default(false).describe("Include the engine's ui_* actions. Default false."),
    game: z.boolean().default(false).describe("Read the running game's InputMap. Default false."),
    instance: z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_input_actions", args),
});

export const setInputAction = defineTool({
  name: "set_input_action",
  toolset: "core",
  status: "stable",
  title: "Create, change or remove an input map action",
  description:
    "Creates an input action, changes its events or deadzone, or removes it, saves project.godot at once and " +
    "refreshes the editor's Input Map tab; with apply_to_game (default true) every running game's InputMap gets " +
    "the change too, so a running game reacts without a restart. A new action takes events (or add_events) and " +
    "deadzone (default 0.2). On an existing action: events replaces the list, add_events adds (an event already " +
    "there is not added twice), remove_events removes (events that were not there are listed in not_present), " +
    "deadzone changes it. remove: true deletes a custom action; on a built-in ui_* action it stores an override " +
    "without events (the engine default cannot be deleted; set its events again to restore it). Action names may " +
    "not contain / : = \\ or \". " +
    EVENT_FORMAT +
    " Result: {action, created | updated | removed: true, events, deadzone, builtin, override, saved, " +
    "applied_to_game, games?, game_errors?, not_present?}.",
  input: z.object({
    action: z.string().min(1).describe('Action name, for example "jump".'),
    events: z.array(inputEvent).max(64).optional().describe("The action's events (replaces the list)."),
    add_events: z.array(inputEvent).max(64).optional().describe("Events to add."),
    remove_events: z.array(inputEvent).max(64).optional().describe("Events to remove."),
    deadzone: z.number().min(0).max(1).optional().describe("Deadzone for analog inputs, 0 to 1."),
    remove: z.boolean().default(false).describe("Delete the action. Default false."),
    apply_to_game: z.boolean().default(true).describe("Also change running games' InputMap. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("set_input_action", args, { timeoutMs: 60_000 }),
});
