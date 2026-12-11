import fs from "node:fs";
import path from "node:path";
import { z } from "zod";
import { currentEndpoint, followEditor } from "../bridge/editor-follow.js";
import { GodotError } from "../bridge/errors.js";
import { comparePixels } from "./image-compare.js";
import { defineTool, type ToolContext } from "./manifest.js";
import { imageMimeType, imageResult, type RichResult } from "./results.js";

/** Forwards the validated arguments to the editor method of the same name. */
const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const since = z
  .number()
  .int()
  .min(0)
  .default(0)
  .describe("Cursor: the next value of an earlier call. Only newer entries are returned. Default 0 (all).");

const SOURCES =
  "source \"editor\" is everything the editor process logs (prints, warnings, script and engine errors with " +
  "file and line). source \"game\" is the output of the game the editor runs, read from the game's log file " +
  "(debug/file_logging, on by default for desktop): prints, warnings, errors and script errors with their " +
  "script location; game_log is \"unavailable\" when file logging is off.";

export const getOutputLog = defineTool({
  name: "get_output_log",
  toolset: "editor",
  status: "stable",
  title: "Read the output log",
  description:
    "Reads the editor's output log, oldest first. Pass next from the previous call as since to get only what " +
    "is new. kinds filters message, warning and error; contains filters by text (case-insensitive). When more " +
    "entries match than limit, tail (default true) returns the newest ones; with tail false the oldest, and " +
    "next then continues after the last returned entry. dropped counts entries after since that the ring " +
    "buffer (2000 entries) no longer holds. " +
    SOURCES +
    " Result: {entries: [{seq, time (Unix ms), kind, source, text, file?, line?, function?}], next, truncated, " +
    "dropped, game_log}.",
  input: z.object({
    since,
    kinds: z.array(z.enum(["message", "warning", "error"])).min(1).optional().describe("Kinds to return. Default: all."),
    source: z.enum(["editor", "game", "all"]).default("all").describe("Where the entries come from. Default all."),
    contains: z.string().optional().describe("Only entries whose text contains this (case-insensitive)."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Maximum entries (1 to 2000, default 200)."),
    tail: z.boolean().default(true).describe("Over the limit, return the newest entries. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_output_log"),
});

export const getEditorErrors = defineTool({
  name: "get_editor_errors",
  toolset: "editor",
  status: "stable",
  title: "Read editor and game errors",
  description:
    "Errors (and warnings unless include_warnings is false) from the editor and the running game, with the " +
    "script file, line, function and GDScript stack when the engine gave them. Identical consecutive entries " +
    "are folded into one with count. Pass next as since to see only new errors. Over the limit the newest are " +
    "returned. " +
    SOURCES +
    " Result: {errors: [{seq, time, kind, source, text, file?, line?, function?, stack?, count}], next, " +
    "truncated, dropped}.",
  input: z.object({
    since,
    include_warnings: z.boolean().default(true).describe("Include warnings. Default true."),
    limit: z.number().int().min(1).max(2000).default(100).describe("Maximum entries (1 to 2000, default 100)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_editor_errors"),
});

export const clearOutput = defineTool({
  name: "clear_output",
  toolset: "editor",
  status: "stable",
  title: "Clear the output log",
  description:
    "Clears the log the log tools read, so later calls with since 0 start after this point, and clears the " +
    "editor's Output panel (panel_cleared false when the panel could not be cleared). Result: " +
    "{cleared_entries, panel_cleared, next}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("clear_output"),
});

/** handler() with a longer per-call timeout. */
const slowHandler =
  (method: string, timeoutMs: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs });

const vector3 = z
  .union([
    z.array(z.number()).length(3),
    z.object({ x: z.number(), y: z.number(), z: z.number() }),
    z.string().min(1),
  ])
  .describe('A 3D vector: [x, y, z], {x, y, z} or "Vector3(x, y, z)".');

const vector2 = z
  .union([z.array(z.number()).length(2), z.object({ x: z.number(), y: z.number() }), z.string().min(1)])
  .describe('A 2D vector: [x, y], {x, y} or "Vector2(x, y)".');

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to read (res:// path). Default: the scene currently edited; a scene that is not open is opened.");

const EXECUTE_MARGIN_MS = 5_000;

export const executeEditorScript = defineTool({
  name: "execute_editor_script",
  toolset: "editor",
  status: "stable",
  title: "Run GDScript in the editor",
  description:
    "The escape hatch: runs GDScript inside the editor process when no other tool does the job. code is the " +
    "body of a function (statically typed or not); it may use return and await. It runs with the editor's full " +
    "rights: it can read, change and delete anything the editor can, including files outside the project. " +
    "Changes it makes are NOT on the undo history unless the code uses EditorInterface.get_editor_undo_redo() " +
    "itself, and edits to the scene do not mark it unsaved unless done through undo/redo. Available: " +
    "EditorInterface and every singleton, `scene` (the edited scene root, or null) and `tree` (the SceneTree). " +
    "A compile error is invalid_params with data.errors lines counted in your code. A runtime error stops the " +
    "code and is listed in errors (the editor keeps running). print() output is captured. On timeout the code " +
    "may still be running in the editor (an await that never resumes). Result: {returned (the return value, " +
    "encoded like property values), output: [lines], errors: [{line, message}], warnings, duration_ms}.",
  input: z.object({
    code: z.string().min(1).describe("Function body to run. Indent with tabs or spaces consistently."),
    timeout_ms: z
      .number()
      .int()
      .min(1)
      .max(120_000)
      .default(10_000)
      .describe("How long to wait for the code to finish (1 to 120000, default 10000)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("execute_editor_script", args, {
      timeoutMs: args.timeout_ms + EXECUTE_MARGIN_MS,
    }),
});

export const getSignals = defineTool({
  name: "get_signals",
  toolset: "editor",
  status: "stable",
  title: "List a node's signals and connections",
  description:
    "Lists the signals of a node in the edited scene with their arguments, the class or script that declares " +
    "each, and its connections. include_inherited false keeps only the signals its script declares (or, " +
    "without a script, its class declares); " +
    "connected_only keeps signals with connections; filter matches names (case-insensitive). Connections the " +
    "editor itself makes to watch the node (to the Scene dock and the like) are left out and counted in " +
    "editor_connections_hidden. A connection's target is a node path relative to the scene root, an absolute " +
    "path for nodes outside the scene, or {$object: class}; saved is true when the connection is stored in the " +
    "scene file. Result: {path, type, script?, scene, signals: [{name, arguments: [{name, type}], defined_in, " +
    "connections: [{target, method, flags, binds, unbinds, saved}]}], editor_connections_hidden?}.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().describe('Node path relative to the scene root ("." is the root).'),
    include_inherited: z.boolean().default(true).describe("Include signals of base classes. Default true."),
    connected_only: z.boolean().default(false).describe("Only signals that have connections. Default false."),
    filter: z.string().optional().describe("Only signals whose name contains this (case-insensitive)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_signals"),
});

export const getUnsavedState = defineTool({
  name: "get_unsaved_state",
  toolset: "editor",
  status: "stable",
  title: "List unsaved scenes and scripts",
  description:
    "Which open scenes and script editor buffers have unsaved changes. A scene that was never saved has path " +
    "null. scripts is null before Godot 4.7 (the script editor did not expose its buffers), with a note. " +
    "Result: {scenes: [{path, root, unsaved, current}], scripts: [{path, unsaved}] | null, any_unsaved, note?}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_unsaved_state"),
});

export const saveAll = defineTool({
  name: "save_all",
  toolset: "editor",
  status: "stable",
  title: "Save all scenes and scripts",
  description:
    "Saves every open scene with unsaved changes and every unsaved script editor buffer (scripts need Godot " +
    "4.7). Scenes that were never saved have no path and are skipped and listed; save them with save_scene. " +
    "No dialog is shown. The scene that was current stays current. Result: {saved_scenes, saved_scripts, " +
    "skipped: [{root, reason}]}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: slowHandler("save_all", 120_000),
});

const RESTART_TIMEOUT_MS = 180_000;

export const reloadProject = defineTool({
  name: "reload_project",
  toolset: "editor",
  status: "stable",
  title: "Rescan the project or restart the editor",
  description:
    "Without restart: rescans the project files, waits for the scan and any import, reloads open scenes and " +
    "script tabs whose files changed on disk and that have no unsaved changes, and lists the ones kept because " +
    "they have unsaved changes. Result: {rescanned: true, duration_ms, reloaded, kept_unsaved, dialogs?}. With " +
    "restart: true the editor restarts (a new process with the same command line) and the call returns when the " +
    "new editor answers. It refuses when anything is unsaved unless save: true (save first; scenes that were " +
    "never saved block it) or discard_unsaved: true (drop the changes), and while a game started from the " +
    "editor runs. Result: {restarted: true, duration_ms, pid, previous_pid}.",
  input: z.object({
    restart: z.boolean().default(false).describe("Restart the editor instead of rescanning. Default false."),
    save: z.boolean().default(false).describe("With restart: save unsaved scenes and scripts first."),
    discard_unsaved: z.boolean().default(false).describe("With restart: drop unsaved changes."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    if (!args.restart) return ctx.editor.call<Record<string, unknown>>("reload_project", args, { timeoutMs: 150_000 });
    const started = Date.now();
    await ctx.editor.connect();
    const projectDir = ctx.editor.projectDir();
    const previous = currentEndpoint(projectDir);
    if (!previous) throw new GodotError("endpoint_missing", "The editor's endpoint file disappeared.");
    await ctx.editor.call("reload_project", args, { timeoutMs: 120_000 });
    const { endpoint } = await followEditor(ctx.editor, projectDir, {
      previous,
      by: "pid",
      timeoutMs: RESTART_TIMEOUT_MS,
      whileOld: async () => {
        let status: Record<string, unknown>;
        try {
          status = await ctx.editor.call<Record<string, unknown>>("restart_status", {}, { timeoutMs: 2_000 });
        } catch {
          return;
        }
        if (status.restarting === false) {
          throw new GodotError(
            "editor_busy",
            "The editor did not restart; it asked a question instead (the dialog was closed).",
            "Read the dialog text in data, resolve what it asks about, and retry.",
            { dialogs: status.dialogs },
          );
        }
      },
    });
    return { restarted: true, duration_ms: Date.now() - started, pid: endpoint.pid, previous_pid: previous.pid };
  },
});

const PLUGIN_RELOAD_TIMEOUT_MS = 60_000;

export const reloadPlugin = defineTool({
  name: "reload_plugin",
  toolset: "editor",
  status: "stable",
  title: "Reload the editor plugin",
  description:
    "Disables and enables this server's editor plugin so changed plugin scripts take effect, then reconnects. " +
    "Refuses (and changes nothing) when a changed plugin script does not compile. Result: {reloaded: true, " +
    "plugin_version, duration_ms, recompiled: [changed scripts]}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (_args, ctx) => {
    const started = Date.now();
    await ctx.editor.connect();
    const projectDir = ctx.editor.projectDir();
    const previous = currentEndpoint(projectDir);
    if (!previous) throw new GodotError("endpoint_missing", "The editor's endpoint file disappeared.");
    await ctx.editor.call("reload_plugin", {}, { timeoutMs: 120_000 });
    const { hello } = await followEditor(ctx.editor, projectDir, {
      previous,
      by: "token",
      timeoutMs: PLUGIN_RELOAD_TIMEOUT_MS,
    });
    const outcome = await ctx.editor.call<Record<string, unknown>>("reload_plugin_result", {});
    if (outcome.reloaded === false) {
      throw new GodotError(
        "internal",
        "The plugin came back with its old code: a changed script did not compile.",
        "Fix the scripts in data.failed and call reload_plugin again.",
        { failed: outcome.failed },
      );
    }
    return {
      reloaded: true,
      plugin_version: hello.plugin_version,
      duration_ms: Date.now() - started,
      recompiled: outcome.recompiled ?? [],
    };
  },
});

export const setAutoDismiss = defineTool({
  name: "set_auto_dismiss",
  toolset: "editor",
  status: "stable",
  title: "Close blocking editor dialogs automatically",
  description:
    "Turns on or off closing of blocking editor dialogs (alerts, confirmations, dependency errors) as soon as " +
    "they appear, with the action cancel (default) or accept; each closed dialog is recorded with its title " +
    "and text. Off by default; it ends when the editor or plugin restarts. Without arguments it only returns " +
    "the state. Result: {enabled, action, dismissed: [{time (Unix ms), title, text, class, action}]} (the last " +
    "50).",
  input: z.object({
    enabled: z.boolean().optional().describe("Turn closing on or off. Omit to keep the current setting."),
    action: z.enum(["cancel", "accept"]).optional().describe("How dialogs are closed. Default cancel."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_auto_dismiss"),
});

export const showEditorDock = defineTool({
  name: "show_editor_dock",
  toolset: "editor",
  status: "stable",
  title: "Show a main screen, dock or bottom panel",
  description:
    "Brings a part of the editor to the front. name is a main screen (2D, 3D, Script, Game, Asset Store) or a " +
    "dock or bottom panel (Scene, FileSystem, Inspector, Signals, Groups, History, Import, Output, Debugger, " +
    "Audio, Animation, Shader Editor, ...), matched without case. An unknown name is not_found with the " +
    "available names. Docks and bottom panels need Godot 4.6; main screens work from 4.5. Result: {shown, " +
    "kind: main_screen | dock | bottom_panel}.",
  input: z.object({ name: z.string().min(1).describe("Main screen, dock or bottom panel name.") }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("show_editor_dock"),
});

const CAMERA_3D_RESULT =
  "3D: {position, rotation_degrees, fov, projection, size? (orthogonal), camera_position? (orthogonal), near, " +
  "far, distance, pivot}. position is the eye point; in an orthogonal view the camera node itself sits far " +
  "behind the pivot (camera_position). distance and pivot are null in a perspective view the user has moved " +
  "since the last set_editor_camera, because a perspective camera does not show how far its pivot is.";

export const getEditorCamera = defineTool({
  name: "get_editor_camera",
  toolset: "editor",
  status: "stable",
  title: "Read the editor's view camera",
  description:
    "Reads the 3D or 2D editor viewport's view (the editor camera, not a Camera3D in the scene). " +
    CAMERA_3D_RESULT +
    " 2D: {offset, zoom}; the 2D values are current only after the 2D screen has been shown.",
  input: z.object({
    viewport: z.enum(["3d", "2d"]).default("3d").describe("Which editor view. Default 3d."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_editor_camera"),
});

export const setEditorCamera = defineTool({
  name: "set_editor_camera",
  toolset: "editor",
  status: "stable",
  title: "Move the editor's view camera",
  description:
    "Moves the 3D or 2D editor view and switches to that main screen. 3D: position (eye point), " +
    "rotation_degrees (pitch x within +-89.95, yaw y, roll z must be 0) or look_at (a point to face), focus (a " +
    "node path to frame), distance (from the eye to the orbit pivot), fov (1 to 179) and projection " +
    "(perspective / orthogonal). Without position, look_at or focus the pivot stays put, so a projection, fov " +
    "or angle change keeps the view centred. The view is moved with the editor's own navigation, so it stays " +
    "where it was put when the user orbits, pans or zooms later. 2D: offset (top-left corner in canvas units), " +
    "zoom (0.01 to 256) and focus (a CanvasItem to centre on). Returns the new state like get_editor_camera. " +
    "A headless editor keeps and reports the camera state but draws nothing; to see the view, run a windowed " +
    "editor and use get_editor_screenshot.",
  input: z.object({
    viewport: z.enum(["3d", "2d"]).default("3d").describe("Which editor view. Default 3d."),
    position: vector3.optional(),
    rotation_degrees: vector3.optional(),
    look_at: vector3.optional(),
    focus: z.string().min(1).optional().describe("Node path (relative to the scene root) to frame."),
    distance: z.number().positive().optional().describe("3D: distance from the eye point to the orbit pivot."),
    fov: z.number().min(1).max(179).optional().describe("3D: vertical field of view in degrees."),
    projection: z.enum(["perspective", "orthogonal"]).optional(),
    offset: vector2.optional(),
    zoom: z.number().min(0.01).max(256).optional().describe("2D: zoom factor."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: slowHandler("set_editor_camera", 60_000),
});

/** Reads the PNG the editor wrote and returns it with the result. */
async function withImage(result: Record<string, unknown>): Promise<RichResult> {
  const file = typeof result.absolute_path === "string" ? result.absolute_path : null;
  const { absolute_path: _absolute, ...structured } = result;
  if (!file) throw new GodotError("internal", "The editor did not say where it wrote the screenshot.");
  const bytes = await fs.promises.readFile(file);
  return imageResult(structured, bytes, imageMimeType(file));
}

export const getEditorScreenshot = defineTool({
  name: "get_editor_screenshot",
  toolset: "editor",
  status: "stable",
  title: "Screenshot the editor",
  description:
    "Captures the whole editor window (target editor), the 3D viewport (3d) or the 2D viewport (2d) and returns " +
    "it as an image, scaled so the longer side is at most max_size (default 1280). The PNG is kept at " +
    "save_path (a res:// .png) or in .godot/mcp_max/screenshots/ (newest 20 kept); compare_screenshots takes " +
    "these paths. Needs a windowed editor: a headless one draws nothing, so the call fails with headless_editor. Result: image plus " +
    "{path, width, height, original_width, original_height, target}.",
  input: z.object({
    target: z.enum(["editor", "3d", "2d"]).default("editor").describe("What to capture. Default editor."),
    max_size: z.number().int().min(1).max(4096).default(1280).describe("Longest side in pixels (1 to 4096)."),
    save_path: z.string().min(1).optional().describe("res:// path of a .png to keep the screenshot at."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    withImage(await ctx.editor.call<Record<string, unknown>>("get_editor_screenshot", args, { timeoutMs: 60_000 })),
});

interface PixelFiles extends Record<string, unknown> {
  width: number;
  height: number;
  same_size: boolean;
  a_raw: string;
  b_raw: string;
}

export const compareScreenshots = defineTool({
  name: "compare_screenshots",
  toolset: "editor",
  status: "stable",
  title: "Compare two images",
  description:
    "Compares two images (PNG, JPG or WebP; res:// paths or files in .godot/mcp_max/screenshots/, captures/ or recordings/) pixel by " +
    "pixel. A pixel counts as changed when one of its channels differs by more than tolerance (0 to 255, default " +
    "8). Images of different sizes are compared after scaling b to a's size (same_size false). regions splits " +
    "the image into grid x grid cells with their changed ratio. diff_path (a res:// .png) writes an image with " +
    "the changed pixels in red. Result: {same_size, width, height, changed_ratio, mean_difference, " +
    "max_difference, bounding_box: {x, y, width, height} | null, regions: [{row, column, changed_ratio}], " +
    "identical, diff_path?}.",
  input: z.object({
    a: z.string().min(1).describe("First image (the reference)."),
    b: z.string().min(1).describe("Second image."),
    tolerance: z.number().int().min(0).max(255).default(8).describe("Per-channel difference that still counts as the same."),
    grid: z.number().int().min(1).max(64).default(4).describe("Regions per side (1 to 64, default 4)."),
    diff_path: z.string().min(1).optional().describe("res:// path of a .png to write the difference image to."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const files = await ctx.editor.call<PixelFiles>("screenshot_pixels", { a: args.a, b: args.b }, { timeoutMs: 60_000 });
    let diffRaw: string | null = null;
    try {
      const [a, b] = await Promise.all([fs.promises.readFile(files.a_raw), fs.promises.readFile(files.b_raw)]);
      const { metrics, diff } = comparePixels(a, b, files.width, files.height, args.tolerance, args.grid, args.diff_path !== undefined);
      const result: Record<string, unknown> = {
        same_size: files.same_size,
        width: files.width,
        height: files.height,
        ...metrics,
        identical: files.same_size && metrics.max_difference === 0,
      };
      if (diff && args.diff_path !== undefined) {
        diffRaw = path.join(path.dirname(files.a_raw), `${path.basename(files.a_raw, "_a.rgba")}_diff.rgba`);
        await fs.promises.writeFile(diffRaw, diff);
        const written = await ctx.editor.call<Record<string, unknown>>(
          "write_png",
          { raw: diffRaw, dest: args.diff_path, width: files.width, height: files.height },
          { timeoutMs: 60_000 },
        );
        diffRaw = null;
        result.diff_path = written.path;
      }
      return result;
    } finally {
      for (const file of [files.a_raw, files.b_raw, diffRaw]) {
        if (file) await fs.promises.rm(file, { force: true });
      }
    }
  },
});

export const EDITOR_TOOLS = [
  getOutputLog,
  getEditorErrors,
  clearOutput,
  executeEditorScript,
  getSignals,
  getUnsavedState,
  saveAll,
  reloadProject,
  reloadPlugin,
  setAutoDismiss,
  showEditorDock,
  getEditorCamera,
  setEditorCamera,
  getEditorScreenshot,
  compareScreenshots,
];
