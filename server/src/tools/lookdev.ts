import fs from "node:fs";
import path from "node:path";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { analyzePixels } from "./image-analysis.js";
import { comparePixels } from "./image-compare.js";
import { defineTool, type ToolContext } from "./manifest.js";
import { MAX_INLINE_IMAGE_BYTES, RichResult, type ImageBlock } from "./results.js";

/**
 * Look-dev tools: see an asset or effect the way the game draws it, measure
 * the picture, and change lighting and look in one step each.
 *
 * Captures render off screen in the editor with a camera of their own
 * (addons/godot_mcp_max/commands/lookdev_capture_commands.gd), so the scene,
 * the selection, the editor's view camera and the undo history stay as they
 * were. The plugin writes PNGs; this side returns them as image content and
 * does the pixel arithmetic (image-analysis.ts, image-compare.ts).
 */

/** Total size of the images one call returns inline. */
const MAX_INLINE_TOTAL_BYTES = 8 * 1024 * 1024;
const CAPTURE_TIMEOUT_MS = 180_000;

const HEADLESS =
  "Captures need a windowed editor: a headless editor draws nothing, so they fail with headless_editor.";

const UNCHANGED =
  "The capture renders off screen with its own camera: the scene, the selection, the editor's view camera and " +
  "the undo history are left as they were, and nothing is added to the scene.";

const viewName = z.enum(["front", "back", "left", "right", "top", "bottom", "three_quarter", "three_quarter_back"]);
const customView = z.object({
  yaw: z.number().min(-360).max(360).describe("Degrees around the target; 0 looks at its front (+Z side), 90 at its right (+X)."),
  pitch: z.number().min(-90).max(90).describe("Degrees above the target (90 straight down, -90 from below)."),
  distance: z.number().positive().optional().describe("Metres from the bounds' centre. Default: fit the bounds."),
  name: z.string().min(1).max(40).optional().describe("Label of the view."),
});
const view = z.union([viewName, customView]);

const size = z
  .tuple([z.number().int().min(16).max(2048), z.number().int().min(16).max(2048)])
  .optional()
  .describe("Size of each rendered image [width, height] (16 to 2048). Default [512, 512].");
const target = z
  .string()
  .min(1)
  .optional()
  .describe("3D node to frame, relative to the scene root. Default: the whole edited scene.");
const layout = z
  .enum(["sheet", "separate"])
  .default("sheet")
  .describe("sheet: one labelled contact sheet (default); separate: one image per view.");
const environment = z
  .enum(["scene", "neutral"])
  .default("scene")
  .describe(
    "scene (default): the scene's own lights and WorldEnvironment as the game draws them (no editor preview sun or sky); " +
      "neutral: a copy of the target alone under a grey studio light, to judge the asset itself.",
  );
const savePath = z
  .string()
  .min(1)
  .optional()
  .describe("Where to keep the PNG: a res:// path or an absolute path ending in .png. Default: .godot/mcp_max/lookdev/ (newest files kept).");
const maxSize = z
  .number()
  .int()
  .min(16)
  .max(4096)
  .default(1024)
  .describe("Longest side of each returned image in pixels (16 to 4096). Default 1024.");

interface WrittenImage {
  path: string;
  absolute_path: string;
  width: number;
  height: number;
  label?: string;
}

/** save_path split into what the plugin writes and where the server copies to. */
function splitSavePath(args: Record<string, unknown>): { pluginArgs: Record<string, unknown>; copyTo: string | null } {
  const { save_path: raw, ...rest } = args;
  if (raw === undefined) return { pluginArgs: rest, copyTo: null };
  const value = String(raw);
  if (value.startsWith("res://")) return { pluginArgs: { ...rest, save_path: value }, copyTo: null };
  if (!path.isAbsolute(value)) {
    throw new GodotError("invalid_params", `save_path ${value} is neither a res:// path nor an absolute path.`, "Pass res://shots/views.png or /absolute/path/views.png.");
  }
  if (path.extname(value).toLowerCase() !== ".png") {
    throw new GodotError("invalid_params", `save_path ${value} must end in .png.`);
  }
  return { pluginArgs: rest, copyTo: value };
}

/**
 * Copies written images to an absolute save_path: a sheet or composed image
 * to that path, separate images to <base>_<label>.png (as the plugin names
 * them for a res:// save_path).
 */
async function copyOut(images: WrittenImage[], copyTo: string, separate: boolean): Promise<string[]> {
  await fs.promises.mkdir(path.dirname(copyTo), { recursive: true });
  const saved: string[] = [];
  for (const image of images) {
    const dest = separate ? `${copyTo.slice(0, -path.extname(copyTo).length)}_${slug(image.label ?? "image")}.png` : copyTo;
    await fs.promises.copyFile(image.absolute_path, dest);
    saved.push(dest);
  }
  return saved;
}

const slug = (label: string): string =>
  label
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "") || "image";

/**
 * Turns a capture result into a RichResult: images inline (up to the
 * limits), absolute paths dropped from the structured part.
 */
async function withImages(result: Record<string, unknown>, copyTo: string | null): Promise<RichResult> {
  const images = (Array.isArray(result.images) ? result.images : []) as WrittenImage[];
  const blocks: ImageBlock[] = [];
  const omitted: string[] = [];
  let total = 0;
  for (const image of images) {
    const bytes = await fs.promises.readFile(image.absolute_path);
    if (bytes.length > MAX_INLINE_IMAGE_BYTES || total + bytes.length > MAX_INLINE_TOTAL_BYTES) {
      omitted.push(image.path);
      continue;
    }
    total += bytes.length;
    blocks.push({ data: bytes.toString("base64"), mimeType: "image/png" });
  }
  const structured: Record<string, unknown> = {
    ...result,
    images: images.map(({ absolute_path: _absolute, ...rest }) => rest),
  };
  if (copyTo) {
    const separate = (result.layout as { kind?: string } | undefined)?.kind === "separate";
    structured.saved = await copyOut(images, copyTo, separate);
  }
  if (omitted.length > 0) {
    structured.images_omitted = `Over the inline limit (${MAX_INLINE_TOTAL_BYTES} bytes in total); read these from their paths: ${omitted.join(", ")}.`;
  }
  return new RichResult(structured, blocks);
}

const capture =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<RichResult> => {
    const { pluginArgs, copyTo } = splitSavePath(args);
    const result = await ctx.editor.call<Record<string, unknown>>(method, pluginArgs, { timeoutMs: CAPTURE_TIMEOUT_MS });
    return withImages(result, copyTo);
  };

export const captureViewSet = defineTool({
  name: "capture_view_set",
  toolset: "lookdev",
  status: "stable",
  title: "Render a set of views of a 3D node",
  description:
    "Renders a 3D node (or the whole edited scene) from several views as the game would draw it: no grid, gizmos " +
    "or selection outline (overlays: true keeps them), and without the editor's preview sun and sky. Each view is " +
    "framed to the node's bounds. views takes names (front, back, left, right, top, bottom, three_quarter, " +
    "three_quarter_back; default front, right, top, three_quarter) or {yaw, pitch, distance?, name?}. " +
    UNCHANGED +
    " " +
    HEADLESS +
    " Result: images plus {views: [{name, yaw, pitch, distance}], bounds: {center, size, radius, found}, target, " +
    "environment, orthogonal, layout: {kind, count, columns?, rows?, cell_size?}, image_size, images: [{path, " +
    "width, height, label}], saved?, notes}.",
  input: z.object({
    target,
    views: z.array(view).min(1).max(16).optional().describe("Views to render, in order (1 to 16)."),
    size,
    layout,
    orthogonal: z.boolean().default(false).describe("Orthogonal projection instead of perspective. Default false."),
    overlays: z.boolean().default(false).describe("Keep the editor's grid and gizmos (environment scene only). Default false."),
    environment,
    save_path: savePath,
    max_size: maxSize,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: capture("capture_view_set"),
});

export const captureTurntable = defineTool({
  name: "capture_turntable",
  toolset: "lookdev",
  status: "stable",
  title: "Render a turntable of a 3D node",
  description:
    "Renders frames evenly spaced around a 3D node: rotate camera (default) moves the camera round the node at " +
    "pitch degrees; rotate light keeps the camera at the front and turns the light instead (the scene's main " +
    "DirectionalLight3D, else its first light, else its sky; with environment neutral the studio key light), to " +
    "see how the surface reacts to light from every side. Whatever is turned is put back. " +
    UNCHANGED +
    " " +
    HEADLESS +
    " Result: images plus {views: [{name, angle, yaw, pitch, distance}], rotate, turned?, bounds, target, " +
    "environment, layout, image_size, images, saved?, notes}.",
  input: z.object({
    target,
    frames: z.number().int().min(1).max(36).default(8).describe("Number of frames (1 to 36). Default 8."),
    pitch: z.number().min(-89).max(89).default(20).describe("Camera pitch in degrees. Default 20."),
    distance: z.number().positive().optional().describe("Camera distance in metres. Default: fit the bounds."),
    rotate: z.enum(["camera", "light"]).default("camera").describe("What turns. Default camera."),
    size,
    layout,
    environment,
    save_path: savePath,
    max_size: maxSize,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: capture("capture_turntable"),
});

export const captureTimeSequence = defineTool({
  name: "capture_time_sequence",
  toolset: "lookdev",
  status: "stable",
  title: "Render particles and animations at chosen times",
  description:
    "Renders the particle systems and AnimationPlayers under target at chosen times after a restart, as a " +
    "labelled sheet: a burst at 0, 0.1, 0.25, 0.5 and 1 s shows how it opens, peaks and fades. times lists " +
    "seconds (up to 36), or duration and frames spread them evenly (default: the effects' own length, 6 frames). " +
    "Particles are simulated to each time (deterministic, same seed every time); animations are seeked. " +
    "camera: editor (default, the editor's current view) or a view as in capture_view_set. After the frames, " +
    "emitting, speed scale, animation and position are put back. game: true captures the running game instead " +
    "(the effects restart there and frames are grabbed in real time; actual_time says when each was drawn). " +
    UNCHANGED +
    " " +
    HEADLESS +
    " Result: images plus {frames: [{time, particles_alive? (an estimate from amount, lifetime and explosiveness), " +
    "actual_time? (game)}], targets: [{path, kind, animation?}], camera, source, layout, image_size, images, " +
    "saved?, notes}.",
  input: z.object({
    target,
    times: z.array(z.number().min(0).max(60)).min(1).max(36).optional().describe("Seconds after the restart (0 to 60)."),
    duration: z.number().positive().max(60).optional().describe("Seconds to spread frames over (with frames)."),
    frames: z.number().int().min(2).max(36).optional().describe("Number of frames over duration (2 to 36). Default 6."),
    animation: z.string().min(1).optional().describe("Animation to play on AnimationPlayers. Default: the assigned or autoplay one."),
    camera: z.union([z.literal("editor"), view]).optional().describe('"editor" (default) or a view.'),
    game: z.boolean().default(false).describe("Capture the running game instead of the editor. Default false."),
    size,
    layout,
    save_path: savePath,
    max_size: maxSize,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const { pluginArgs, copyTo } = splitSavePath(args);
    const longest = Math.max(0, ...(args.times ?? [args.duration ?? 10]));
    const result = await ctx.editor.call<Record<string, unknown>>("capture_time_sequence", pluginArgs, {
      timeoutMs: CAPTURE_TIMEOUT_MS + longest * 1000,
    });
    return withImages(result, copyTo);
  },
});

// --- comparison and analysis ------------------------------------------------------

interface RawImage extends Record<string, unknown> {
  raw: string;
  width: number;
  height: number;
  path: string;
  source: string;
}

const captureSpec = z
  .object({
    view: z.union([z.literal("editor"), view]).optional().describe('"editor" (the editor\'s current view, default) or a view.'),
    target,
    size,
    environment: environment.optional(),
  })
  .describe("What to capture: the editor's view (default) or a view of target.");

const imageInput = z
  .union([z.string().min(1), z.object({ capture: captureSpec })])
  .describe('An image path (res:// or a file in .godot/mcp_max/), "capture" (the editor\'s view now), or {capture: {...}}.');

/** Pixels of an image path, "capture" or {capture}. */
async function rawOf(ctx: ToolContext, input: string | { capture: Record<string, unknown> }): Promise<RawImage> {
  if (input === "capture") return ctx.editor.call<RawImage>("lookdev_image_raw", { capture: {} }, { timeoutMs: CAPTURE_TIMEOUT_MS });
  if (typeof input === "string") return ctx.editor.call<RawImage>("lookdev_image_raw", { path: input }, { timeoutMs: 60_000 });
  return ctx.editor.call<RawImage>("lookdev_image_raw", { capture: input.capture }, { timeoutMs: CAPTURE_TIMEOUT_MS });
}

/** Nearest-neighbour scaling of RGBA8 pixels. */
function resize(pixels: Buffer, width: number, height: number, toWidth: number, toHeight: number): Buffer {
  const out = Buffer.alloc(toWidth * toHeight * 4);
  for (let y = 0; y < toHeight; y++) {
    const sy = Math.min(height - 1, Math.floor(((y + 0.5) * height) / toHeight));
    for (let x = 0; x < toWidth; x++) {
      const sx = Math.min(width - 1, Math.floor(((x + 0.5) * width) / toWidth));
      pixels.copy(out, (y * toWidth + x) * 4, (sy * width + sx) * 4, (sy * width + sx) * 4 + 4);
    }
  }
  return out;
}

async function readRaw(image: RawImage): Promise<Buffer> {
  try {
    return await fs.promises.readFile(image.raw);
  } finally {
    await fs.promises.rm(image.raw, { force: true });
  }
}

const describeSource = (image: RawImage): Record<string, unknown> => {
  const out: Record<string, unknown> = { source: image.source, path: image.path, width: image.width, height: image.height };
  if (image.mark !== undefined) out.mark = image.mark;
  return out;
};

export const captureComparison = defineTool({
  name: "capture_comparison",
  toolset: "lookdev",
  status: "stable",
  title: "Compare two looks",
  description:
    "Compares a before and an after image and returns them composed (mode side_by_side, diff, split or all) with " +
    "numbers. Each of before and after is an image path, \"capture\" (the editor's view, rendered as the game " +
    "draws it) or {capture: {view?, target?, size?, environment?}}. Two-call form: {mark: name} renders and " +
    "stores the before image with its camera; after the change, {against: name} renders again with the same " +
    "camera and settings and compares. A pixel counts as changed when a channel differs by more than tolerance " +
    "(0 to 255, default 8). " +
    UNCHANGED +
    " Result: image plus {mode, before, after, width, height, same_size, changed_fraction, mean_delta, max_delta " +
    "(0 to 255), bounding_box, regions: [{row, column, changed_ratio}], identical, path, saved?}; with mark: " +
    "{mark, path, width, height, camera} and the image stored.",
  input: z.object({
    before: imageInput.optional(),
    after: imageInput.optional(),
    mark: z.string().regex(/^[A-Za-z0-9_-]{1,64}$/).optional().describe("Store a before capture under this name."),
    against: z.string().regex(/^[A-Za-z0-9_-]{1,64}$/).optional().describe("Compare a new capture with the mark of this name."),
    capture: captureSpec.optional().describe("With mark: what to capture (default the editor's view)."),
    mode: z.enum(["side_by_side", "diff", "split", "all"]).default("side_by_side").describe("How to compose the images. Default side_by_side."),
    tolerance: z.number().int().min(0).max(255).default(8).describe("Per-channel difference that still counts as the same."),
    grid: z.number().int().min(1).max(16).default(4).describe("Regions per side (1 to 16). Default 4."),
    save_path: savePath,
    max_size: maxSize,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const forms = [args.mark !== undefined, args.against !== undefined, args.before !== undefined || args.after !== undefined];
    if (forms.filter(Boolean).length !== 1) {
      throw new GodotError(
        "invalid_params",
        "Pass before and after, or mark (to store a before image), or against (to compare with a stored mark).",
      );
    }
    if (args.mark !== undefined) {
      const { copyTo } = splitSavePath(args);
      const stored = await ctx.editor.call<Record<string, unknown> & { absolute_path: string }>(
        "lookdev_mark",
        { mark: args.mark, capture: args.capture ?? {} },
        { timeoutMs: CAPTURE_TIMEOUT_MS },
      );
      const { absolute_path: file, ...rest } = stored;
      const bytes = await fs.promises.readFile(file);
      const structured: Record<string, unknown> = { ...rest };
      if (copyTo) {
        await fs.promises.mkdir(path.dirname(copyTo), { recursive: true });
        await fs.promises.copyFile(file, copyTo);
        structured.saved = [copyTo];
      }
      return new RichResult(structured, bytes.length <= MAX_INLINE_IMAGE_BYTES ? [{ data: bytes.toString("base64"), mimeType: "image/png" }] : []);
    }
    if (args.against === undefined && (args.before === undefined || args.after === undefined)) {
      throw new GodotError("invalid_params", "Pass both before and after.");
    }
    let before: RawImage;
    let after: RawImage;
    if (args.against !== undefined) {
      before = await ctx.editor.call<RawImage>("lookdev_image_raw", { mark: args.against }, { timeoutMs: 60_000 });
      after = await ctx.editor.call<RawImage>("lookdev_image_raw", { capture: { from_mark: args.against } }, { timeoutMs: CAPTURE_TIMEOUT_MS });
    } else {
      before = await rawOf(ctx, args.before!);
      after = await rawOf(ctx, args.after!);
    }
    const tmp = path.dirname(before.raw);
    const files: string[] = [];
    try {
      const a = await readRaw(before);
      let b = await readRaw(after);
      const sameSize = before.width === after.width && before.height === after.height;
      if (!sameSize) b = resize(b, after.width, after.height, before.width, before.height);
      const { width, height } = before;
      const { metrics, diff } = comparePixels(a, b, width, height, args.tolerance, args.grid, args.mode === "diff" || args.mode === "all");
      const write = async (name: string, data: Buffer): Promise<{ raw: string; width: number; height: number }> => {
        const file = path.join(tmp, `lookdev_compare_${Date.now()}_${process.pid}_${files.length}_${name}.rgba`);
        await fs.promises.writeFile(file, data);
        files.push(file);
        return { raw: file, width, height };
      };
      let images: { raw: string; width: number; height: number }[] = [];
      let labels: string[] = [];
      let composeLayout = "row";
      if (args.mode === "side_by_side") {
        images = [await write("before", a), await write("after", b)];
        labels = ["before", "after"];
      } else if (args.mode === "split") {
        images = [await write("before", a), await write("after", b)];
        labels = ["before", "after"];
        composeLayout = "split";
      } else if (args.mode === "diff") {
        images = [await write("diff", diff!)];
        labels = ["diff"];
      } else {
        images = [await write("before", a), await write("after", b), await write("diff", diff!)];
        labels = ["before", "after", "diff"];
      }
      const { pluginArgs, copyTo } = splitSavePath({ save_path: args.save_path });
      const composed = await ctx.editor.call<WrittenImage>(
        "lookdev_compose",
        { images, layout: composeLayout, labels, max_size: args.max_size, prefix: `comparison_${args.mode}`, ...pluginArgs },
        { timeoutMs: 60_000 },
      );
      files.length = 0;
      const result: Record<string, unknown> = {
        mode: args.mode,
        before: describeSource(before),
        after: describeSource(after),
        width,
        height,
        same_size: sameSize,
        changed_fraction: metrics.changed_ratio,
        mean_delta: metrics.mean_difference,
        max_delta: metrics.max_difference,
        bounding_box: metrics.bounding_box,
        regions: metrics.regions,
        identical: sameSize && metrics.max_difference === 0,
        images: [{ ...composed, label: args.mode }],
      };
      if (args.against !== undefined) result.mark = args.against;
      if (pluginArgs.save_path !== undefined) result.saved = [composed.path];
      return withImages(result, copyTo);
    } finally {
      for (const file of files) await fs.promises.rm(file, { force: true });
    }
  },
});

export const analyzeImage = defineTool({
  name: "analyze_image",
  toolset: "lookdev",
  status: "stable",
  title: "Measure an image",
  description:
    "Measures an image and names what stands out: luminance (mean, median, 5th and 95th percentile, 16-bin " +
    "histogram), clipped black and white, contrast (p95 - p5), saturation (over pixels whose brightest channel is at least 0.1; measured is their share), average and dominant colours, a grid " +
    "of mean luminance per cell, sharpness and noise, and findings such as too dark (mean under 0.12), flat " +
    "(contrast under 0.25), more than 2% clipped white, or a blown-out cell, each with its threshold and a " +
    "suggestion. image is a path (res:// or a file in .godot/mcp_max/); source editor renders the editor's view " +
    "as the game draws it (needs a windowed editor), source game screenshots the running game. Values are " +
    "display values (sRGB-encoded, 0 to 1), as a person sees them, not linear light. Result: {size, region?, " +
    "luminance, clipped, contrast, saturation, average_color, dominant_colors: [{color, share}], grid, sharpness, " +
    "noise, findings: [{what, where?, value, threshold, suggestion}], values, image: {source, path}}.",
  input: z.object({
    image: z.string().min(1).optional().describe("Image path. Default: source."),
    source: z.enum(["editor", "game"]).optional().describe("Without image: editor (default) or game."),
    capture: captureSpec.optional().describe("With source editor: what to capture."),
    grid: z
      .tuple([z.number().int().min(1).max(32), z.number().int().min(1).max(32)])
      .default([4, 4])
      .describe("Grid [rows, columns] of mean luminance (1 to 32 each). Default [4, 4]."),
    region: z
      .object({ x: z.number().int().min(0), y: z.number().int().min(0), width: z.number().int().min(1), height: z.number().int().min(1) })
      .optional()
      .describe("Measure only this rectangle, in pixels of the image."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    if (args.image !== undefined && (args.source !== undefined || args.capture !== undefined)) {
      throw new GodotError("invalid_params", "Pass image or source, not both.");
    }
    if (args.capture !== undefined && args.source === "game") {
      throw new GodotError("invalid_params", "capture is for source editor; the game is captured as it is drawn.");
    }
    let raw: RawImage;
    if (args.image !== undefined) {
      raw = await ctx.editor.call<RawImage>("lookdev_image_raw", { path: args.image }, { timeoutMs: 60_000 });
    } else if (args.source === "game") {
      const shot = await ctx.editor.call<{ path: string }>("get_game_screenshot", { max_size: 4096 }, { timeoutMs: 60_000 });
      raw = await ctx.editor.call<RawImage>("lookdev_image_raw", { path: shot.path }, { timeoutMs: 60_000 });
      raw.source = "game";
    } else {
      raw = await ctx.editor.call<RawImage>("lookdev_image_raw", { capture: args.capture ?? {} }, { timeoutMs: CAPTURE_TIMEOUT_MS });
      raw.source = "editor";
    }
    const pixels = await readRaw(raw);
    if (args.region) {
      const { x, y, width, height } = args.region;
      if (x >= raw.width || y >= raw.height || x + width > raw.width || y + height > raw.height) {
        throw new GodotError(
          "invalid_params",
          `region {x: ${x}, y: ${y}, width: ${width}, height: ${height}} does not fit the ${raw.width}x${raw.height} image.`,
          undefined,
          { width: raw.width, height: raw.height },
        );
      }
    }
    const analysis = analyzePixels(pixels, raw.width, raw.height, {
      grid: args.grid,
      ...(args.region ? { region: args.region } : {}),
    });
    return { ...analysis, image: { source: raw.source, path: raw.path } };
  },
});

// --- shaders, lights and looks ------------------------------------------------------

const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs: 60_000 });

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const EDIT_RESULT =
  "The call is one undo step in the scene's history and marks the scene unsaved; the result carries scene, " +
  "unsaved and undo_action (null when nothing changed). A call that fails changes nothing.";

export const validateShader = defineTool({
  name: "validate_shader",
  toolset: "lookdev",
  status: "stable",
  title: "Check a shader",
  description:
    "Compiles a shader and describes it, without the shader editor and without saving or assigning anything. " +
    "Pass one of: path (a .gdshader, a .gdshaderinc, or a ShaderMaterial .tres), code (shader text; type adds " +
    "shader_type when the code has none), or node (a node whose material has a shader; surface picks a surface " +
    "index or a material target such as material_override). Errors in included files name that file and the " +
    "line of the #include. Works in a headless editor: its renderer runs the same shader compiler front end. " +
    "Warnings are the editor's unused-declaration warnings, worked out from the text. Result: {valid, compiled, " +
    "reason?, source, errors: [{line, column?, message, file, include_chain?, source_line}], warnings: [{code, " +
    "message, line, file?}], shader_type, render_modes, uniforms: [{name, type, value_type, hint?, default?, " +
    "group?, line, file?}], varyings, functions: [{name, returns, arguments, line}], constants, includes, uses: " +
    "{screen_texture, depth_texture, normal_roughness, time, discard, alpha}, notes}.",
  input: z.object({
    path: z.string().min(1).optional().describe("Shader, shader include or ShaderMaterial file."),
    code: z.string().min(1).max(200_000).optional().describe("Shader text to check."),
    type: z.enum(["spatial", "canvas_item", "particles", "sky", "fog"]).optional().describe("With code: the shader type when the code has no shader_type line."),
    node: z.string().min(1).optional().describe("Node whose ShaderMaterial to check, relative to the scene root."),
    surface: z.union([z.number().int().min(0), z.string().min(1)]).optional().describe("With node: surface index or material target."),
    scene: sceneTarget,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("validate_shader"),
});

export const setupLightRig = defineTool({
  name: "setup_light_rig",
  toolset: "lookdev",
  status: "stable",
  title: "Light a 3D node with a rig",
  description:
    "Adds a ready-made light rig placed around a target's bounds (or the whole scene): three_point (key, fill and " +
    "rim spots), studio_soft (soft key, fill, bounce), outdoor_sun (sun with sky fill and ground bounce), " +
    "dramatic_rim (low key, two strong rims), night_moon (blue moon, fill, rim). Lights sit under a Node3D " +
    "named name (default LightRig) under parent; their range, angle and energy are scaled to the bounds, so a " +
    "small prop and a large room get the same light. intensity scales every energy, key_color replaces the key " +
    "or sun colour, shadows turns the shadows of the rig off when false. A rig of that name is refused unless " +
    "replace is true. " +
    EDIT_RESULT +
    " Result: {rig, path, lights: [{path, type, role: key | fill | rim | sun | bounce, energy, color}], target, " +
    "bounds, replaced, renderer, notes, scene, unsaved, undo_action, changes}.",
  input: z.object({
    scene: sceneTarget,
    rig: z.enum(["three_point", "studio_soft", "outdoor_sun", "dramatic_rim", "night_moon"]).describe("The rig."),
    target: z.string().min(1).optional().describe("3D node to light, relative to the scene root. Default: the whole scene."),
    parent: z.string().min(1).optional().describe('Parent of the rig node. Default "." (the root).'),
    name: z.string().min(1).optional().describe("Name of the rig node. Default LightRig."),
    intensity: z.number().positive().max(100).optional().describe("Multiplier of every light's energy. Default 1."),
    key_color: z.unknown().optional().describe('Colour of the key light or sun, for example "#ffd0a0".'),
    shadows: z.boolean().optional().describe("false turns off the rig's shadows. Default true."),
    replace: z.boolean().optional().describe("Replace an existing node of that name. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_light_rig"),
});

export const LOOK_PRESETS = ["filmic_day", "golden_hour", "overcast", "night", "stylized_bright", "moody_interior", "neutral_studio"] as const;
export const LOOK_FEATURES = ["tonemap", "glow", "ssao", "ssil", "sdfgi", "fog", "volumetric_fog", "adjustments", "sky", "sun"] as const;

export const applyLookPreset = defineTool({
  name: "apply_look_preset",
  toolset: "lookdev",
  status: "stable",
  title: "Apply a look preset",
  description:
    "Gives a 3D scene a look: the environment (tonemapping, glow, SSAO, SSIL, SDFGI, fog, volumetric fog, colour " +
    "adjustments, sky and ambient light) of a setup_environment preset of the same name, and its sun. Presets: " +
    "filmic_day, golden_hour, overcast, night, stylized_bright, moody_interior (no sun), neutral_studio. " +
    "strength (0 to 1, default 1) moves numbers and colours only that far from the current values. features " +
    "picks what to apply (default all). The scene's WorldEnvironment is made when missing; the sun is the " +
    "scene's first DirectionalLight3D, or a new Lighting/Sun. With renderer_check (default true) features the " +
    "project's renderer does not draw (Mobile and Compatibility: sdfgi, ssao, ssil, volumetric_fog) are skipped " +
    "and named. " +
    EDIT_RESULT +
    " Result: {preset, strength, world_environment, sun?, applied: {property: {old, new}}, skipped: [{feature, " +
    "reason}], created, renderer, warnings, scene, unsaved, undo_action}.",
  input: z.object({
    scene: sceneTarget,
    preset: z.enum(LOOK_PRESETS).describe("The look."),
    strength: z.number().min(0).max(1).optional().describe("How far to move towards the look (0 to 1). Default 1."),
    features: z.array(z.enum(LOOK_FEATURES)).min(1).max(10).optional().describe("What to apply. Default all."),
    renderer_check: z.boolean().optional().describe("Skip features the renderer does not draw. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("apply_look_preset"),
});

export const LOOKDEV_TOOLS = [
  captureViewSet,
  captureTurntable,
  captureTimeSequence,
  captureComparison,
  analyzeImage,
  validateShader,
  setupLightRig,
  applyLookPreset,
];
