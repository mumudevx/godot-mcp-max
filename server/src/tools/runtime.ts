import fs from "node:fs";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { defineTool, type ToolContext } from "./manifest.js";
import { imageMimeType, imageResult, MAX_INLINE_IMAGE_BYTES, RichResult, type ImageBlock } from "./results.js";

/**
 * Runtime tools: they talk to the game the editor is running, through the
 * game bridge autoload and the debugger channel. Every one needs a game
 * started with play_scene.
 */

const instance = z
  .number()
  .int()
  .min(0)
  .max(63)
  .optional()
  .describe("With Debug > Run Multiple Instances: which running game (0 = the first). Default 0.");

const GAME_ERRORS =
  "Errors: game_not_running (no game, or a game without the bridge autoload), game_paused (the game is stopped " +
  "in the Godot debugger at a script error or breakpoint: data has reason, stack and the error; it cannot answer " +
  "until it is continued from the editor or stopped), game_exited (the game ended during the call), timeout.";

const GAME_PATHS =
  "Node paths are absolute from the root (\"/root/Main/Player\") or relative to the current scene (\"Player\", " +
  "\".\"); results report absolute paths. A path that does not resolve is not_found with close paths in " +
  "data.suggestions.";

/** Margin over the plugin's own wait, so the plugin's timeout error wins. */
const MARGIN_MS = 10_000;

const forward =
  (method: string, timeoutMs: number = 30_000) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs });

const propertyNames = z
  .array(z.string().min(1))
  .max(200)
  .optional()
  .describe('Properties to read, for example ["position", "position:x", "hp"]. Default: all readable ones.');

export const getGameSceneTree = defineTool({
  name: "get_game_scene_tree",
  toolset: "runtime",
  status: "stable",
  title: "Get the running game's scene tree",
  description:
    "Returns the live node tree of the running game, as it is now (nodes created at runtime included). Result: " +
    "{root, total_nodes, returned_nodes, truncated, current_scene (absolute path or null), paused (the SceneTree " +
    "is paused), matched_nodes? (with a filter)}. A node is {name, type, path (absolute), script?, instance? " +
    "(scene file it was instanced from), groups? (without engine-internal groups), visible? (CanvasItem, Node3D " +
    "and Window), properties?, children, children_omitted?}. Without a filter nodes are listed breadth-first up " +
    "to limit. filter_type (engine class or script class_name, subclasses included) and filter_group keep only " +
    "matching nodes (matched: true) and the ancestors that lead to them. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    root: z
      .string()
      .optional()
      .describe('Node to start from. Default: the current scene. "/root" includes the autoloads.'),
    max_depth: z.number().int().min(1).max(64).default(6).describe("Levels to list, the start node being 1 (1 to 64). Default 6."),
    limit: z.number().int().min(1).max(5000).default(500).describe("Most nodes to return (1 to 5000). Default 500."),
    include_properties: z
      .array(z.string().min(1))
      .max(50)
      .optional()
      .describe('Properties to read on every node that has them, for example ["position", "hp"].'),
    filter_type: z.string().min(1).optional().describe("Only nodes of this class or script class_name."),
    filter_group: z.string().min(1).optional().describe("Only nodes in this group."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("get_game_scene_tree"),
});

export const getGameNodeProperties = defineTool({
  name: "get_game_node_properties",
  toolset: "runtime",
  status: "stable",
  title: "Read a node's properties in the running game",
  description:
    "Reads the current property values of a node in the running game, script variables included (exported or " +
    "not). names picks properties, also indexed ones (\"position:x\", \"mesh:size\"); an unknown name is not_found " +
    "with suggestions. changed_only keeps values that differ from the class or script default. Values use the " +
    "same encoding as get_node_properties (vectors as \"Vector2(1, 2)\", resources as {$resource, class}, nodes " +
    "as {$node: absolute path, class}). Result: {path, type, script?, properties: {name: {value, type}}, total, " +
    "truncated}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    path: z.string().min(1).describe("The node."),
    names: propertyNames,
    changed_only: z.boolean().default(false).describe("Only values that differ from their default. Default false."),
    limit: z.number().int().min(1).max(1000).default(200).describe("Most properties to return (1 to 1000). Default 200."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("get_game_node_properties"),
});

export const batchGetProperties = defineTool({
  name: "batch_get_properties",
  toolset: "runtime",
  status: "stable",
  title: "Read properties of many nodes in one frame",
  description:
    "Reads properties of up to 100 nodes of the running game in the same frame, so the values are consistent " +
    "with each other. A node that does not exist gives found: false; property names a node does not have are " +
    "listed in missing instead of failing the call. Result: {results: [{path, found, properties: {name: {value, " +
    "type}}, missing}], frame}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    queries: z
      .array(
        z.object({
          path: z.string().min(1).describe("The node."),
          names: z.array(z.string().min(1)).min(1).max(200).describe("Properties to read."),
        }),
      )
      .min(1)
      .max(100)
      .describe("Nodes and the properties to read on each (1 to 100 entries)."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("batch_get_properties"),
});

export const setGameNodeProperty = defineTool({
  name: "set_game_node_property",
  toolset: "runtime",
  status: "stable",
  title: "Change a property in the running game",
  description:
    "Sets a property of a node in the running game. The change lives only in the running game: it is not saved, " +
    "not on the editor's undo history, and gone when the game restarts (use update_property to change the " +
    "scene). property may be indexed (\"position:x\", \"modulate:a\", \"mesh:size\"). value is read for the " +
    "property's type like update_property does: [x, y] or \"Vector2(1, 2)\", \"#ff0000\", enum names, res:// paths " +
    "for resources, null to clear. Setters in scripts run. Result: {path, property, old_value, value (read back), " +
    "type}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    path: z.string().min(1).describe("The node."),
    property: z.string().min(1).describe('Property name or path, for example "position" or "position:x".'),
    value: z.unknown().describe("The new value."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    if (!("value" in args)) throw new GodotError("invalid_params", "value is required (null clears an object property).");
    return ctx.editor.call<Record<string, unknown>>("set_game_node_property", args, { timeoutMs: 30_000 });
  },
});

export const executeGameScript = defineTool({
  name: "execute_game_script",
  toolset: "runtime",
  status: "stable",
  title: "Run GDScript in the running game",
  description:
    "Runs GDScript inside the running game, the runtime twin of execute_editor_script. code is the body of a " +
    "function; it may use return and await. Available: `scene` (the current scene), `tree` (the SceneTree), every " +
    "autoload and class. It can change anything in the game; nothing is saved to the project. A compile error is " +
    "invalid_params with data.errors lines counted in your code (the editor checks the code first, so the game " +
    "is not stopped). A runtime error stops the game in the Godot debugger; the tool lets it continue, lists the " +
    "error in errors with its line and sets resumed_after_error: true (the code stops at the error). print() " +
    "output is captured. On timeout the code may still be running in the game. Result: {returned (encoded like " +
    "property values), output: [lines], errors: [{line, message}], warnings, duration_ms, resumed_after_error?}. " +
    GAME_ERRORS,
  input: z.object({
    code: z.string().min(1).describe("Function body to run. Indent with tabs or spaces consistently."),
    timeout_ms: z
      .number()
      .int()
      .min(1)
      .max(120_000)
      .default(10_000)
      .describe("How long to wait for the code to finish (1 to 120000, default 10000)."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("execute_game_script", args, { timeoutMs: args.timeout_ms + MARGIN_MS * 2 }),
});

export const waitForNode = defineTool({
  name: "wait_for_node",
  toolset: "runtime",
  status: "stable",
  title: "Wait for a node in the running game",
  description:
    "Waits until the running game has a node, checking every frame: by path, group (any node in it) or type " +
    "(engine class or script class_name; exactly one of the three). gone: true waits until no such node exists. " +
    "property with equals waits until the node's property has that value (read for the property's type; floats " +
    "and vectors compare approximately). Not meeting the condition in time is a normal result. Result: {found " +
    "(the condition was met; with gone: the node is gone), path? (the node, when one exists), value? (the " +
    "property's current value), waited_ms}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    path: z.string().min(1).optional().describe("Node path to wait for."),
    group: z.string().min(1).optional().describe("Group to wait for a member of."),
    type: z.string().min(1).optional().describe("Class or class_name to wait for."),
    timeout_ms: z.number().int().min(0).max(60_000).default(5000).describe("How long to wait (0 to 60000). Default 5000."),
    gone: z.boolean().default(false).describe("Wait until the node no longer exists. Default false."),
    property: z.string().min(1).optional().describe("Property to compare (needs equals)."),
    equals: z.unknown().optional().describe("Value the property must have."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("wait_for_node", args, { timeoutMs: args.timeout_ms + MARGIN_MS * 2 }),
});

export const findNodesByScript = defineTool({
  name: "find_nodes_by_script",
  toolset: "runtime",
  status: "stable",
  title: "Find nodes in the running game by script",
  description:
    "Lists the nodes of the running game (autoloads included) that use a script, given as a res:// path or a " +
    "class_name; with include_subclasses (default true) also nodes whose script extends it. An unknown class_name " +
    "is not_found with suggestions. Result: {script (res:// path), nodes: [{path, type, script}], total, " +
    "truncated}. " +
    GAME_ERRORS,
  input: z.object({
    script: z.string().min(1).describe('res:// path of the script, or its class_name, for example "Enemy".'),
    include_subclasses: z.boolean().default(true).describe("Include scripts that extend it. Default true."),
    limit: z.number().int().min(1).max(5000).default(100).describe("Most nodes to return (1 to 5000). Default 100."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("find_nodes_by_script"),
});

export const getAutoload = defineTool({
  name: "get_autoload",
  toolset: "runtime",
  status: "stable",
  title: "Inspect autoloads in the running game",
  description:
    "Without name: the project's autoloads as the running game has them, in load order: {autoloads: [{name, " +
    "path (absolute node path, null when it failed to load), type, script?, file, singleton}]}. The addon's own " +
    "GodotMcpMaxBridge is one of them. With name: that autoload's properties like get_game_node_properties " +
    "(names, changed_only and limit apply), plus name. An unknown name is not_found with suggestions. " +
    GAME_ERRORS,
  input: z.object({
    name: z.string().min(1).optional().describe("Autoload name. Default: list them all."),
    names: propertyNames,
    changed_only: z.boolean().default(false).describe("With name: only values that differ from their default."),
    limit: z.number().int().min(1).max(1000).default(200).describe("With name: most properties to return. Default 200."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("get_autoload"),
});

const monitorInput = {
  monitors: z
    .array(z.string().min(1))
    .min(1)
    .max(100)
    .optional()
    .describe(
      "Monitor names: fps, process_time, physics_process_time, memory_static, object_count, node_count, " +
        "orphan_node_count, render_draw_calls, physics_active_objects, any Performance constant in lower case " +
        "(time_navigation_process, render_video_mem_used, ...), or a custom monitor (\"game/enemies\"). Default: " +
        "the first nine plus every custom monitor.",
    ),
  samples: z
    .number()
    .int()
    .min(1)
    .max(120)
    .default(1)
    .describe("Frames to sample (1 to 120). Above 1 every monitor is {min, max, mean}. Default 1."),
};

const MONITOR_NOTES =
  "Times are in seconds, memory in bytes. Headless (headless: true) the renderer is a dummy: render_* monitors " +
  "and video memory are 0. Unknown names are invalid_params with suggestions and data.known.";

export const getPerformanceMonitors = defineTool({
  name: "get_performance_monitors",
  toolset: "runtime",
  status: "stable",
  title: "Read the running game's performance monitors",
  description:
    "Reads Performance monitors of the running game, once or over several frames. Result: {monitors: {name: " +
    "value | {min, max, mean}}, frames, headless, custom_monitors (names the game registered)}. " +
    MONITOR_NOTES +
    " " +
    GAME_ERRORS,
  input: z.object({ ...monitorInput, instance }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("get_performance_monitors", args, { timeoutMs: 30_000 + args.samples * 200 }),
});

export const getEditorPerformance = defineTool({
  name: "get_editor_performance",
  toolset: "runtime",
  status: "stable",
  title: "Read the editor's performance monitors",
  description:
    "Reads Performance monitors of the editor process itself (no game needed), once or over several frames. " +
    "Result: {monitors: {name: value | {min, max, mean}}, frames, headless, custom_monitors, open_scenes " +
    "(res:// paths), godot_version}. " +
    MONITOR_NOTES,
  input: z.object(monitorInput),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("get_editor_performance", args, { timeoutMs: 30_000 + args.samples * 200 }),
});

/** Reads the PNG the editor wrote and returns it with the result. */
async function withImage(result: Record<string, unknown>): Promise<RichResult> {
  const file = typeof result.absolute_path === "string" ? result.absolute_path : null;
  const { absolute_path: _absolute, ...structured } = result;
  if (!file) throw new GodotError("internal", "The editor did not say where it wrote the screenshot.");
  const bytes = await fs.promises.readFile(file);
  return imageResult(structured, bytes, imageMimeType(file));
}

const HEADLESS_NOTE =
  "Needs a windowed game: a game run with --headless draws nothing, so the call fails with headless_game " +
  "(remove --headless from Project Settings > Editor > Run > Main Run Args and play again). A game window that " +
  "draws no frame (minimised, or fully covered on macOS, where the engine skips drawing it) fails within about " +
  "2 s with game_not_drawing instead of waiting.";

export const getGameScreenshot = defineTool({
  name: "get_game_screenshot",
  toolset: "runtime",
  status: "stable",
  title: "Screenshot the running game",
  description:
    "Captures the running game's window (its root viewport, the next frame drawn) and returns it as an image, " +
    "scaled so the longer side is at most max_size (default 1280). The PNG is kept at save_path (a res:// .png) " +
    "or in .godot/mcp_max/screenshots/ (newest 20 kept); compare_screenshots takes these paths. " +
    HEADLESS_NOTE +
    " Result: image plus {path, width, height, original_width, original_height, frame}. " +
    GAME_ERRORS,
  input: z.object({
    max_size: z.number().int().min(1).max(4096).default(1280).describe("Longest side in pixels (1 to 4096)."),
    save_path: z.string().min(1).optional().describe("res:// path of a .png to keep the screenshot at."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    withImage(await ctx.editor.call<Record<string, unknown>>("get_game_screenshot", args, { timeoutMs: 60_000 })),
});

/** Total size of the images capture_frames returns inline. */
export const MAX_INLINE_FRAMES_BYTES = 8 * 1024 * 1024;

interface CapturedFrame {
  index: number;
  frame: number;
  time_ms: number;
  path: string;
  absolute_path?: string;
  width: number;
  height: number;
}

export const captureFrames = defineTool({
  name: "capture_frames",
  toolset: "runtime",
  status: "stable",
  title: "Capture a few frames of the running game",
  description:
    "Captures count frames of the running game, interval_frames apart, scaled to max_size, and returns them as " +
    "images in order. The PNGs are kept in a new folder under .godot/mcp_max/captures/ (newest 5 folders kept); " +
    `compare_screenshots takes their paths. Inline images are capped at ${MAX_INLINE_FRAMES_BYTES} bytes in total: ` +
    "frames past the cap are only on disk and listed in not_inlined. " +
    HEADLESS_NOTE +
    " Result: images plus {folder, frames: [{index, frame (engine frame number), time_ms (since the first), path, " +
    "width, height}], not_inlined?}. " +
    GAME_ERRORS,
  input: z.object({
    count: z.number().int().min(1).max(30).default(4).describe("Frames to capture (1 to 30). Default 4."),
    interval_frames: z.number().int().min(1).max(120).default(10).describe("Frames between captures (1 to 120). Default 10."),
    max_size: z.number().int().min(1).max(4096).default(640).describe("Longest side in pixels. Default 640."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const timeoutMs = Math.min(300_000, 30_000 + args.count * args.interval_frames * 50) + MARGIN_MS;
    const result = await ctx.editor.call<{ folder: string; frames: CapturedFrame[] }>("capture_frames", args, { timeoutMs });
    const images: ImageBlock[] = [];
    const notInlined: number[] = [];
    let total = 0;
    const frames = [];
    for (const frame of result.frames) {
      const { absolute_path: file, ...rest } = frame;
      frames.push(rest);
      if (!file) {
        notInlined.push(frame.index);
        continue;
      }
      const bytes = await fs.promises.readFile(file);
      if (bytes.length > MAX_INLINE_IMAGE_BYTES || total + bytes.length > MAX_INLINE_FRAMES_BYTES) {
        notInlined.push(frame.index);
        continue;
      }
      total += bytes.length;
      images.push({ data: bytes.toString("base64"), mimeType: imageMimeType(file) });
    }
    const structured: Record<string, unknown> = { folder: result.folder, frames };
    if (notInlined.length > 0) structured.not_inlined = notInlined;
    return new RichResult(structured, images);
  },
});

export const recordFrames = defineTool({
  name: "record_frames",
  toolset: "runtime",
  status: "stable",
  title: "Record the running game to PNG frames",
  description:
    "Records the running game for duration_ms at fps frames per second into numbered PNG files " +
    "(frame_00001.png, ...) in a new folder under .godot/mcp_max/recordings/ (newest 5 recordings kept), scaled " +
    "to max_size. No images are returned; read the files from folder. dropped_frames counts slots the game was " +
    "too slow to fill (a frame is written once per slot at most). " +
    HEADLESS_NOTE +
    " Result: {folder, absolute_folder, frames (files written), fps, duration_ms, dropped_frames}. " +
    GAME_ERRORS,
  input: z.object({
    duration_ms: z.number().int().min(1).max(30_000).default(2000).describe("How long to record (1 to 30000). Default 2000."),
    fps: z.number().int().min(1).max(60).default(10).describe("Frames per second (1 to 60). Default 10."),
    max_size: z.number().int().min(1).max(4096).default(640).describe("Longest side in pixels. Default 640."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("record_frames", args, { timeoutMs: args.duration_ms + 60_000 + MARGIN_MS }),
});

const PARTIAL =
  "A game that exits, pauses in the debugger or does not answer in time ends the call with what was collected " +
  "so far, ended_by (game_exited, game_paused or timeout) and error.";

export const monitorProperties = defineTool({
  name: "monitor_properties",
  toolset: "runtime",
  status: "stable",
  title: "Sample node properties over time in the running game",
  description:
    "Samples properties of nodes of the running game every frame (or every interval_frames frames, in " +
    "_process or with physics: true in _physics_process) for duration_ms or a number of frames, and returns the " +
    "values with their frame and time, plus a summary per property: first, last, changes, and min / max for " +
    "numbers. Up to 50 targets; properties are checked before sampling starts (a wrong name is not_found " +
    "with suggestions). only_changes (default true) records a value only when it differs from the last one " +
    "recorded. A node freed during the run records {\"$gone\": true} once and its summary has gone {frame, " +
    "time_ms}. At most 20000 values are kept (truncated: true). " +
    GAME_PATHS +
    " Result: {samples: [{frame, time_ms, values: {\"<path>:<property>\": value}}], summary: [{path, property, " +
    "first, last, changes, min?, max?, gone?}], truncated, frames, sampled, duration_ms, ended_by: duration | frames}. " +
    "Samples are taken at the start of a frame, before the nodes run their own _process (_physics_process). Values use the " +
    "value encoding. " +
    PARTIAL +
    " " +
    GAME_ERRORS,
  input: z.object({
    targets: z
      .array(z.object({ path: z.string().min(1), property: z.string().min(1).describe('For example "position", "position:x" or "hp".') }))
      .min(1)
      .max(50)
      .describe("Node paths and properties to sample."),
    duration_ms: z.number().int().min(1).max(60_000).optional().describe("How long to sample. Default 1000 (when frames is not given)."),
    frames: z.number().int().min(1).max(3600).optional().describe("Sample this many times instead (each interval_frames frames)."),
    interval_frames: z.number().int().min(1).max(600).default(1).describe("Sample every n frames. Default 1."),
    physics: z.boolean().default(false).describe("Sample in physics frames instead of process frames."),
    only_changes: z.boolean().default(true).describe("Record a value only when it changed. Default true."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const frames = args.frames ? args.frames * args.interval_frames * 70 : 0;
    const timeoutMs = 2 * (args.duration_ms ?? (frames > 0 ? 0 : 1000)) + frames + 30_000 + MARGIN_MS;
    return ctx.editor.call<Record<string, unknown>>("monitor_properties", args, { timeoutMs });
  },
});

export const watchSignals = defineTool({
  name: "watch_signals",
  toolset: "runtime",
  status: "stable",
  title: "Record signal emissions in the running game",
  description:
    "Connects to signals of nodes of the running game and records every emission with its frame, time and " +
    "arguments (encoded when emitted), for duration_ms (default 5000), until a given signal or a number of " +
    "emissions, or until max_events. A target is {path, signal} (one signal), {path} (every signal of the node) " +
    "or {group, signal?} (every node of the group). A missing signal on a path target is not_found with the " +
    "node's signals and suggestions. Everything is disconnected at the end. " +
    GAME_PATHS +
    " Result: {events: [{frame, time_ms, path, signal, args}], counts: {\"<path>:<signal>\": n}, watched (number " +
    "of connections), truncated, duration_ms, ended_by: duration | until | max_events, warnings?}. " +
    PARTIAL +
    " " +
    GAME_ERRORS,
  input: z.object({
    targets: z
      .array(
        z.object({
          path: z.string().min(1).optional(),
          group: z.string().min(1).optional(),
          signal: z.string().min(1).optional(),
        }),
      )
      .min(1)
      .max(50)
      .describe('For example [{"path": "Player", "signal": "hit"}, {"group": "enemies", "signal": "died"}].'),
    duration_ms: z.number().int().min(1).max(60_000).default(5000).describe("Longest watch. Default 5000."),
    until: z
      .union([
        z.object({ signal_count: z.number().int().min(1).max(10_000) }),
        z.object({ path: z.string().min(1), signal: z.string().min(1) }),
      ])
      .optional()
      .describe("End early: after n emissions in all, or when this signal is emitted (it is recorded too)."),
    max_events: z.number().int().min(1).max(10_000).default(500).describe("Stop after this many events. Default 500."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("watch_signals", args, { timeoutMs: 2 * args.duration_ms + 30_000 + MARGIN_MS }),
});

export const setGameSpeed = defineTool({
  name: "set_game_speed",
  toolset: "runtime",
  status: "stable",
  title: "Change the running game's speed",
  description:
    "Changes how fast the running game runs: speed sets Engine.time_scale (0 to 100; 1 is normal, 0 stops " +
    "delta-based motion), paused sets SceneTree.paused, physics_ticks sets Engine.physics_ticks_per_second. The " +
    "values the game had before the first change are kept, and reset: true restores them. The change lasts until " +
    "the game stops; nothing is saved. Result: {speed, paused, physics_ticks_per_second, previous: {same fields}, " +
    "reset?}. " +
    GAME_ERRORS,
  input: z.object({
    speed: z.number().min(0).max(100).optional().describe("Engine.time_scale."),
    paused: z.boolean().optional().describe("SceneTree.paused."),
    physics_ticks: z.number().int().min(1).max(1000).optional().describe("Engine.physics_ticks_per_second."),
    reset: z.boolean().optional().describe("Restore the values from before the first change."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("set_game_speed"),
});

// --- UI and world interaction --------------------------------------------------

const UI_WALK =
  "The UI walk covers every Control of the game (also inside embedded popups and windows and inside SubViewports " +
  "shown by a SubViewportContainer), PopupMenu items and Label3D nodes. Text comes from Label (as drawn: " +
  "uppercase, visible_characters), RichTextLabel (parsed text, no BBCode), buttons, OptionButton (selected " +
  "item), LineEdit and TextEdit (placeholder when empty, flagged), SpinBox, ProgressBar (percentage), ItemList, " +
  "Tree and TabBar / TabContainer items (each with its own rect), tooltip_text (reported apart: not drawn until " +
  "hovered) and Label3D (through the current camera). Text drawn by scripts (draw_string in _draw) or inside " +
  "textures cannot be found. Rects are [x, y, width, height] in viewport coordinates. on_screen means some part " +
  "is inside the viewport and not clipped by a clip_contents parent; covered_by names the Control a click at the " +
  "element's centre would reach instead (the engine's own GUI picking rules: a transparent Control that stops " +
  "the mouse covers too).";

export const findUiElements = defineTool({
  name: "find_ui_elements",
  toolset: "runtime",
  status: "stable",
  title: "Find the UI elements of the running game",
  description:
    "Lists what a player can see and use: Controls that show text or take input, with their text, rectangle, " +
    "visibility, whether they are on screen, covered, disabled or focused, their value (toggle state, range " +
    "value, selected item) and items. " +
    UI_WALK +
    " Filters: root (search below a node), text (case-insensitive substring of the text or an item; exact: " +
    "the whole text, case-sensitive), type (a class, also a script class_name), visible_only (default true: " +
    "visible in the tree, which still includes off-screen and covered ones), interactive_only (buttons, edits, " +
    "ranges, lists, trees, tabs). Result: {elements: [{path, type, text, rect, visible, on_screen, visible_rect?, " +
    "covered_by?: {path, type, text?}, disabled?, focused?, value?, tooltip?, placeholder?, clipped?, " +
    "offscreen_reason?, items?: [{index, text, rect, on_screen, selected?, disabled?}], options?, kind? " +
    "(popup_menu, label3d)}], total, truncated, viewport_size}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    root: z.string().min(1).optional().describe("Search below this node. Default: the whole game."),
    text: z.string().min(1).optional().describe("Only elements whose text or an item contains this (case-insensitive)."),
    exact: z.boolean().optional().describe("text must equal the whole text (case-sensitive, ignoring surrounding spaces)."),
    type: z.string().min(1).optional().describe("Only elements of this class (or a subclass), e.g. Button, Label."),
    visible_only: z.boolean().default(true).describe("Only elements visible in the tree. Default true."),
    interactive_only: z.boolean().optional().describe("Only elements that take input."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Maximum elements returned. Default 200."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("find_ui_elements"),
});

export const clickButtonByText = defineTool({
  name: "click_button_by_text",
  toolset: "runtime",
  status: "stable",
  title: "Click a button of the running game by its text",
  description:
    "Finds a visible button by the text it shows and clicks its centre through the real input path (a simulated " +
    "left click, like simulate_mouse_click), so the game reacts as to a player's click; pressed is never emitted " +
    "directly. text is a case-insensitive substring (exact: the whole text, case-sensitive). type: default any " +
    "BaseButton (Button, CheckBox, LinkButton, OptionButton, ...), a class name, \"tab\" (tabs of a TabBar or " +
    "TabContainer) or \"item\" (rows of an ItemList). wait_ms waits for it to appear. Refusals: no match is " +
    "not_found with the texts on screen in data.visible_texts; several matches without index are invalid_params " +
    "listing them (pass index); a disabled, covered (data.covered_by) or off-screen match is invalid_params with " +
    "the reason. " +
    UI_WALK +
    " Result: {clicked: {path, type, text, position, item?}, pressed_emitted (the button's pressed, tab_clicked or " +
    "item_clicked signal fired during the click), frame, events_sent, target?, waited_ms}. " +
    GAME_ERRORS,
  input: z.object({
    text: z.string().min(1).describe("The text the button shows."),
    exact: z.boolean().optional().describe("Match the whole text, case-sensitive."),
    type: z.string().min(1).optional().describe('A class (default BaseButton), "tab" or "item".'),
    index: z.number().int().min(0).optional().describe("Which of several matches, in tree order."),
    wait_ms: z.number().int().min(0).max(60_000).optional().describe("Wait up to this long for a match to appear."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("click_button_by_text", args, { timeoutMs: 30_000 + (args.wait_ms ?? 0) }),
});

const point = z.union([z.tuple([z.number(), z.number()]), z.tuple([z.number(), z.number(), z.number()])]);

export const findNearbyNodes = defineTool({
  name: "find_nearby_nodes",
  toolset: "runtime",
  status: "stable",
  title: "Find nodes near a node or a point in the running game",
  description:
    "Lists the nodes within radius of an origin (a node path or a global position: [x, y] for 2D, [x, y, z] for " +
    "3D), nearest first, by global position (a Control's centre). 2D origins compare with Node2D and Control " +
    "nodes, 3D origins with Node3D nodes; a type of the other dimension is invalid_params. Hidden nodes are left " +
    "out unless include_hidden. Result: {origin: {path?, position}, dimension (2d or 3d), radius, nodes: [{path, " +
    "type, distance, position, groups}], total, truncated}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    origin: z.union([z.string().min(1), point]).describe("A node path, or a global position [x, y] or [x, y, z]."),
    radius: z.number().positive().describe("Distance in pixels (2D) or units (3D)."),
    type: z.string().min(1).optional().describe("Only nodes of this class (or a subclass, or a script class_name)."),
    group: z.string().min(1).optional().describe("Only nodes in this group."),
    limit: z.number().int().min(1).max(1000).default(50).describe("Maximum nodes returned. Default 50."),
    include_hidden: z.boolean().optional().describe("Include hidden nodes."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: forward("find_nearby_nodes"),
});

const movementActions = z
  .object({
    left: z.string().min(1).optional(),
    right: z.string().min(1).optional(),
    up: z.string().min(1).optional(),
    down: z.string().min(1).optional(),
    forward: z.string().min(1).optional(),
    back: z.string().min(1).optional(),
  })
  .optional()
  .describe(
    'Input map actions that move the character: {"left", "right", "up", "down"} in 2D, {"left", "right", ' +
      '"forward", "back"} in 3D. Default: guessed from the input map (move_left, left, walk_left, ...; ui_* actions are not used); ' +
      "actions_used and actions_guessed say what was used.",
  );

const NAVIGATION =
  "The character moves only by simulated input: the movement actions are held and released like a player's " +
  "keys (eight directions; an axis is let go within half the arrive distance), so the game's own movement code, " +
  "physics and collisions decide where it goes. In 3D, directions are relative to the current camera " +
  "(relative_to camera, the default when there is one) or to the world axes (-Z is forward). Without up and down " +
  "actions in 2D (a platformer) only the horizontal distance counts (horizontal_only). A timeout or a character " +
  "that stops getting closer for stuck_ms is a normal result with arrived false (stuck says where); everything " +
  "held is released at the end. A game that stops or pauses ends the call with the last position and ended_by.";

export const navigateTo = defineTool({
  name: "navigate_to",
  toolset: "runtime",
  status: "stable",
  title: "Walk a character to a target in the running game",
  description:
    "Drives a Node2D or Node3D character to a target (a global position or a node, followed while it moves). " +
    "method: auto (default: path_input when the character's navigation map has regions, else direct_input), " +
    "path_input (follow the NavigationServer path around obstacles with the movement actions), agent (set the " +
    "character's NavigationAgent target_position and steer to its next path position; when no movement actions " +
    "exist the game's own code is expected to move it), direct_input (steer straight at the target). A target off " +
    "the navigation mesh gives unreachable: true and a path to the closest point (ended_by closest_point). " +
    NAVIGATION +
    " Result: {node, arrived, ended_by (arrived, closest_point, navigation_finished, stuck, timeout, node_gone, " +
    "no_path), method, target, arrive_distance, distance_left, position, duration_ms, path: [points], trail: " +
    "[positions every 100 ms], actions_used, actions_guessed, released, held, stuck?: {position, for_ms, " +
    "distance_left}, unreachable?, horizontal_only?, notes?}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    node: z.string().min(1).describe("The character (a Node2D or Node3D, usually a CharacterBody)."),
    target: z.union([z.string().min(1), point]).describe("A global position, or a node path."),
    method: z.enum(["auto", "agent", "path_input", "direct_input"]).default("auto").describe("How to get there. Default auto."),
    actions: movementActions,
    arrive_distance: z.number().positive().optional().describe("Close enough: default 16 pixels (2D) or 0.5 units (3D)."),
    relative_to: z.enum(["auto", "camera", "world"]).default("auto").describe("3D: what forward means. Default auto."),
    timeout_ms: z.number().int().min(100).max(120_000).default(15_000).describe("Give up after this long. Default 15000."),
    stuck_ms: z
      .number()
      .int()
      .min(100)
      .max(60_000)
      .default(1500)
      .describe("Stop when the remaining way has not shrunk for this long. Default 1500."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("navigate_to", args, { timeoutMs: 45_000 + (args.timeout_ms ?? 15_000) }),
});

export const moveTo = defineTool({
  name: "move_to",
  toolset: "runtime",
  status: "stable",
  title: "Move a node to a position in the running game",
  description:
    "mode teleport (default) sets the node's global position at once: a test set-up shortcut, not something a " +
    "player can do, so it skips the game's movement rules and collisions. reset_physics (default true) zeroes a " +
    "CharacterBody's velocity or a RigidBody's velocities and its physics state, and resets physics " +
    "interpolation, so the body does not carry its old motion. mode input walks there with the direct_input " +
    "steering of navigate_to instead (honest for a test: the game's own movement code moves it). " +
    NAVIGATION +
    " Result: {node, from, to, mode, type?, reset_physics?} for teleport, the navigate_to result plus from, to " +
    "and mode for input. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    node: z.string().min(1).describe("The node to move."),
    position: point.describe("Global position: [x, y] (2D) or [x, y, z] (3D)."),
    mode: z.enum(["teleport", "input"]).default("teleport").describe("teleport (default) or input."),
    reset_physics: z.boolean().default(true).describe("teleport: stop a physics body's motion. Default true."),
    actions: movementActions,
    arrive_distance: z.number().positive().optional().describe("input: close enough (as navigate_to)."),
    relative_to: z.enum(["auto", "camera", "world"]).default("auto").describe("input, 3D: what forward means."),
    timeout_ms: z.number().int().min(100).max(120_000).default(15_000).describe("input: give up after this long."),
    stuck_ms: z.number().int().min(100).max(60_000).default(1500).describe("input: stuck detection, as navigate_to."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("move_to", args, { timeoutMs: 45_000 + (args.timeout_ms ?? 15_000) }),
});

export const RUNTIME_TOOLS = [
  getGameSceneTree,
  getGameNodeProperties,
  batchGetProperties,
  setGameNodeProperty,
  executeGameScript,
  waitForNode,
  findNodesByScript,
  getAutoload,
  getPerformanceMonitors,
  getEditorPerformance,
  getGameScreenshot,
  captureFrames,
  recordFrames,
  monitorProperties,
  watchSignals,
  setGameSpeed,
  findUiElements,
  clickButtonByText,
  findNearbyNodes,
  navigateTo,
  moveTo,
];
