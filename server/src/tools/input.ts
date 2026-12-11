import fs from "node:fs";
import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";
import { imageMimeType, MAX_INLINE_IMAGE_BYTES, RichResult, type ImageBlock } from "./results.js";

/**
 * Input tools: simulated keys, mouse and input map actions in the running
 * game, sent inside the game with Input.parse_input_event (the path real
 * device events take), so polling (Input.is_action_pressed, get_vector, ...)
 * and the _input / _gui_input / _unhandled_input callbacks see them alike.
 * The real mouse pointer and keyboard are never touched.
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
  "in the Godot debugger; it cannot answer until it is continued or stopped), game_exited (the game ended during " +
  "the call), timeout.";

const RELEASE =
  "Everything a call presses is released before it returns unless hold is true (or action / mode is \"press\"); " +
  "held inputs are listed in held and released by release_all: true on any input tool (alone, it only releases), " +
  "when the game stops, and when the editor plugin is disabled or its last client disconnects. The timing runs " +
  "inside the game, so a timed-out or disconnected call still releases. Events reach the game one frame after " +
  "they are sent; the call returns after they have arrived.";

const POSITIONS =
  "Positions are viewport coordinates: [0, 0] is the top left of the game's viewport and the size is " +
  "get_viewport().get_visible_rect().size (the project's viewport size, widened by stretch aspect expand), the " +
  "coordinates Controls use. The tool converts them for the window, so they are right under every stretch mode " +
  "and window size. node aims at a node's centre on screen: a Control's rectangle, a 2D node's position (through " +
  "its canvas and any Camera2D), a 3D node through the current Camera3D. A position outside the viewport, or a " +
  "node that is hidden, off screen, behind the camera or in a SubViewport, is invalid_params with the rectangle " +
  "and viewport_size. Note: a windowed game's get_viewport().get_mouse_position() keeps reporting the real " +
  "pointer (headless it follows the simulated one); read event.position in input callbacks instead.";

const timing = {
  frames: z
    .number()
    .int()
    .min(0)
    .max(3600)
    .optional()
    .describe("Hold a tap for this many process frames."),
  duration_ms: z
    .number()
    .int()
    .min(0)
    .max(60_000)
    .optional()
    .describe(
      "Hold a tap for this many milliseconds. Default (neither): the shortest hold both _process and " +
        "_physics_process see, at least two frames and one physics tick.",
    ),
};

const releaseAll = z
  .boolean()
  .optional()
  .describe("Release every held simulated input first. Alone (no other input), only releases.");

const modifiers = z
  .array(z.enum(["shift", "ctrl", "alt", "meta", "cmd", "command", "control", "option"]))
  .max(4)
  .optional()
  .describe('Modifier flags, for example ["shift"]. For keys the modifier keys are pressed too.');

const vec2 = z.tuple([z.number(), z.number()]);

/** Timeout of one input call: the hold plus a margin. */
function holdTimeout(args: { duration_ms?: number | undefined; frames?: number | undefined; double?: boolean | undefined }): number {
  const factor = args.double ? 2 : 1;
  return 30_000 + ((args.duration_ms ?? 0) + (args.frames ?? 0) * 70) * factor;
}

const call =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, { timeoutMs: holdTimeout(args as never) });

const keySpec = z.union([
  z.string().min(1),
  z.object({
    keycode: z.union([z.string(), z.number().int()]).optional(),
    physical_keycode: z.union([z.string(), z.number().int()]).optional(),
    unicode: z.union([z.string().length(1), z.number().int()]).optional(),
  }),
]);

const keyFields = {
  key: keySpec
    .optional()
    .describe(
      'A key name as Godot prints it ("W", "Space", "Escape", "Enter", "Left", "F1"), a combination ("Shift+A", ' +
        '"Ctrl+S"), or {"keycode"?, "physical_keycode"?, "unicode"?}. The event carries keycode, physical_keycode ' +
        "and key_label alike (a US layout), so it matches input map events of every key mode.",
    ),
  action: z.enum(["tap", "press", "release"]).default("tap").describe("tap (press and release), press (and keep held) or release."),
  ...timing,
  hold: z.boolean().optional().describe("Keep the key held after a tap's press (same as action press)."),
  modifiers,
  text: z
    .string()
    .min(1)
    .max(1000)
    .optional()
    .describe("Type this text into the focused control: one key event pair with unicode per character, all sent in one frame."),
};

export const simulateKey = defineTool({
  name: "simulate_key",
  toolset: "input",
  status: "stable",
  title: "Press a key in the running game",
  description:
    "Sends a key press and release (or only a press or a release) to the running game, or types text into the " +
    "focused control. An unknown key name is invalid_params with suggestions. Result: {key, events_sent, held, " +
    "actions_triggered (input map actions the key matches), frame (engine frame of the press), was_held? (for " +
    "release), released? (with release_all)}; for text {text, events_sent, held}. " +
    RELEASE +
    " " +
    GAME_ERRORS,
  input: z.object({ ...keyFields, release_all: releaseAll, instance }),
  minGodot: "4.5",
  usesEditor: true,
  handler: call("simulate_key"),
});

const pointFields = {
  position: vec2.optional().describe("[x, y] in viewport coordinates."),
  node: z.string().min(1).optional().describe("A node to aim at: its centre on screen."),
};

const clickFields = {
  ...pointFields,
  button: z
    .enum(["left", "right", "middle", "wheel_up", "wheel_down", "wheel_left", "wheel_right", "xbutton1", "xbutton2"])
    .default("left")
    .describe("Mouse button. Wheel buttons send one press and release in the same frame."),
  double: z.boolean().optional().describe("A double click: a second press with double_click set."),
  action: z.enum(["click", "press", "release"]).default("click").describe("click (press and release), press (keep held) or release."),
  hold: z.boolean().optional().describe("Keep the button held (same as action press)."),
  modifiers,
  ...timing,
};

export const simulateMouseClick = defineTool({
  name: "simulate_mouse_click",
  toolset: "input",
  status: "stable",
  title: "Click in the running game",
  description:
    "Moves the simulated pointer to a position or a node and clicks there (a motion event first, so hover and " +
    "focus follow), or only presses or releases a button. " +
    POSITIONS +
    " Result: {position (what was sent, viewport coordinates), button, node? (absolute path), events_sent, held, " +
    "target? ({path, type}: the Control under the pointer after the click, from Viewport.gui_get_hovered_control), " +
    "frame}. " +
    RELEASE +
    " " +
    GAME_ERRORS,
  input: z.object({ ...clickFields, release_all: releaseAll, instance }),
  minGodot: "4.5",
  usesEditor: true,
  handler: call("simulate_mouse_click"),
});

const moveFields = {
  ...pointFields,
  relative: vec2.optional().describe("[dx, dy]: move by this much instead (mouse-look); the position is not checked."),
  duration_ms: z.number().int().min(0).max(60_000).optional().describe("Glide over this many milliseconds instead of jumping."),
  steps: z.number().int().min(0).max(1000).optional().describe("Motion events of the glide (default: one per frame of duration_ms, or 1)."),
  buttons: z
    .array(z.enum(["left", "right", "middle", "xbutton1", "xbutton2"]))
    .max(5)
    .optional()
    .describe("Buttons held during the move (a drag): pressed at the start, released at the end unless hold."),
  hold: z.boolean().optional().describe("Keep the drag's buttons held at the end."),
  modifiers,
};

export const simulateMouseMove = defineTool({
  name: "simulate_mouse_move",
  toolset: "input",
  status: "stable",
  title: "Move the mouse in the running game",
  description:
    "Moves the simulated pointer: to a position or a node, or by relative (for mouse-look; events carry relative " +
    "and velocity). With duration_ms or steps it glides in several motion events; with buttons it drags. The real " +
    "pointer does not move. " +
    POSITIONS +
    " Result: {from, to (viewport coordinates), node?, events_sent, held, frame}. " +
    RELEASE +
    " " +
    GAME_ERRORS,
  input: z.object({ ...moveFields, release_all: releaseAll, instance }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("simulate_mouse_move", args, { timeoutMs: holdTimeout(args) + (args.steps ?? 0) * 70 }),
});

const actionFields = {
  action: z.string().min(1).optional().describe('An input map action of the running game, for example "jump". Required unless release_all alone.'),
  strength: z.number().min(0).max(1).optional().describe("0 to 1 (get_action_strength, get_axis, get_vector). Default 1."),
  mode: z.enum(["tap", "press", "release"]).default("tap").describe("tap (press and release), press (keep held) or release."),
  hold: z.boolean().optional().describe("Keep the action held (same as mode press)."),
  ...timing,
};

export const simulateAction = defineTool({
  name: "simulate_action",
  toolset: "input",
  status: "stable",
  title: "Trigger an input map action in the running game",
  description:
    "Presses (and releases) an input map action directly, as an InputEventAction: Input.is_action_pressed, " +
    "is_action_just_pressed, get_action_strength, get_axis and get_vector see it, and _input receives the " +
    "InputEventAction. An unknown action is not_found with suggestions from the game's InputMap. Result: {action, " +
    "strength, events_sent, held, frame, was_held?}. " +
    RELEASE +
    " " +
    GAME_ERRORS,
  input: z.object({ ...actionFields, release_all: releaseAll, instance }),
  minGodot: "4.5",
  usesEditor: true,
  handler: call("simulate_action"),
});

const stepSchema = z
  .object({
    key: keySpec.optional(),
    action: z.string().optional(),
    click: z.union([z.object(clickFields), vec2, z.string()]).optional(),
    move: z.union([z.object(moveFields), vec2, z.string()]).optional(),
    wait_ms: z.number().int().min(0).max(60_000).optional(),
    wait_frames: z.number().int().min(0).max(3600).optional(),
    wait_for: z
      .object({
        node: z.string().min(1),
        property: z.string().optional(),
        equals: z.unknown().optional(),
        gone: z.boolean().optional(),
        timeout_ms: z.number().int().min(0).max(60_000).optional(),
      })
      .optional(),
    screenshot: z.literal(true).optional(),
  })
  .passthrough();

interface SequenceResult {
  steps: Array<{ result?: Record<string, unknown> }>;
  screenshots?: Array<{ path: string; absolute_path?: string }>;
  [key: string]: unknown;
}

/** Sum of the waits of a sequence, for the timeout. */
function sequenceTimeout(steps: Array<Record<string, unknown>>): number {
  let total = 60_000;
  for (const step of steps) {
    total += 500 + holdTimeout(step as never) - 30_000;
    if (typeof step.wait_ms === "number") total += step.wait_ms;
    if (typeof step.wait_frames === "number") total += step.wait_frames * 70;
    const waitFor = step.wait_for as { timeout_ms?: number } | undefined;
    if (waitFor) total += waitFor.timeout_ms ?? 5000;
    for (const kind of ["click", "move"] as const) {
      const fields = step[kind];
      if (fields && typeof fields === "object" && !Array.isArray(fields)) {
        total += holdTimeout(fields as never) - 30_000 + (((fields as { steps?: number }).steps ?? 0) * 70);
      }
    }
    if (step.screenshot) total += 10_000;
  }
  return Math.min(total, 960_000);
}

export const simulateSequence = defineTool({
  name: "simulate_sequence",
  toolset: "input",
  status: "stable",
  title: "Run a timed input sequence in the running game",
  description:
    "Runs up to 500 steps inside the game with frame-accurate timing (no round trips between steps). A step is " +
    'one of {"key": ..., fields of simulate_key}, {"action": "jump", fields of simulate_action}, {"click": ' +
    '{fields of simulate_mouse_click} | [x, y] | "NodePath"}, {"move": {fields of simulate_mouse_move} | [x, y] | ' +
    '"NodePath"}, {"wait_ms": n}, {"wait_frames": n}, {"wait_for": {"node", "property"?, "equals"?, "gone"?, ' +
    '"timeout_ms"}} (like wait_for_node; not met in time is a step error), {"screenshot": true} (a windowed game ' +
    "only). Every step's fields and actions are checked before the first step runs; positions and node targets " +
    "are checked when their step runs (a node may appear during the sequence). stop_on_error (default true) ends the sequence at the " +
    "first failed step. Everything the sequence pressed is released at the end, also after a failure. A game that " +
    "stops, pauses in the debugger or times out ends the call with the steps done so far and ended_by. Result: " +
    "{steps: [{index, kind, ok, result | error, at_ms (since the start), frame (engine frame the step started " +
    "in)}], completed, held, released_at_end, duration_ms, frames, screenshots: [{path, width, height, frame}], " +
    "ended_by?, error?} plus the screenshots as images. " +
    GAME_ERRORS,
  input: z.object({
    steps: z.array(stepSchema).min(1).max(500).describe("The steps, in order."),
    stop_on_error: z.boolean().default(true).describe("Stop at the first failed step. Default true."),
    release_all: releaseAll,
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const result = await ctx.editor.call<SequenceResult>("simulate_sequence", args, {
      timeoutMs: sequenceTimeout(args.steps as Array<Record<string, unknown>>),
    });
    const images: ImageBlock[] = [];
    const notInlined: string[] = [];
    const strip = (shot: { absolute_path?: string } & Record<string, unknown>): Record<string, unknown> => {
      const { absolute_path: _file, ...rest } = shot;
      return rest;
    };
    for (const shot of result.screenshots ?? []) {
      const file = shot.absolute_path;
      if (!file) continue;
      const bytes = await fs.promises.readFile(file);
      if (bytes.length > MAX_INLINE_IMAGE_BYTES) notInlined.push(shot.path);
      else images.push({ data: bytes.toString("base64"), mimeType: imageMimeType(file) });
    }
    const steps = result.steps.map((step) =>
      step.result && typeof step.result.absolute_path === "string" ? { ...step, result: strip(step.result) } : step,
    );
    const structured: Record<string, unknown> = {
      ...result,
      steps,
      screenshots: (result.screenshots ?? []).map((shot) => strip(shot)),
    };
    if (notInlined.length > 0) structured.not_inlined = notInlined;
    return images.length > 0 ? new RichResult(structured, images) : structured;
  },
});

export const INPUT_TOOLS = [simulateKey, simulateMouseClick, simulateMouseMove, simulateAction, simulateSequence];
