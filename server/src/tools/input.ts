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

// --- recording ---------------------------------------------------------------

const RECORDING_FORMAT =
  'A recording is JSON: {format: "godot-mcp-max/input-recording", version: 1, godot_version, recorded_at, scene, ' +
  "physics_ticks_per_second, time_scale, viewport_size, include, sources, duration_ms, frames, physics_ticks, " +
  "ended_by, truncated, events: [{frame, tick, ms (since the start), type (key, mouse_button, mouse_motion, action, " +
  "joypad_button, joypad_motion, touch, drag), the event's fields (key names, buttons, viewport positions, " +
  "modifiers, device, ...), device_event? (true for events from a real device)}]}. Every event is recorded as the " +
  "root viewport receives it (simulated and real), before any node sees it.";

export const startRecording = defineTool({
  name: "start_recording",
  toolset: "input",
  status: "stable",
  title: "Start recording the input of the running game",
  description:
    "Records every input event the running game receives from now on (simulated ones from the input tools and " +
    "real device input in a windowed game), with its process frame, physics tick and time, until stop_recording. " +
    "One recording per game: a second start is invalid_params unless restart is true; it is refused while a replay " +
    "runs. sources limits it to simulated or device events (a windowed game's real pointer moving over the window " +
    "is device input). It ends by itself at max_events or max_duration_ms (ended_by says which). Result: " +
    "{recording: true, started_frame, started_tick, started_ms, include, sources, max_events, max_duration_ms, " +
    "restarted?}. " +
    GAME_ERRORS,
  input: z.object({
    include: z
      .array(z.enum(["key", "mouse_button", "mouse_motion", "action", "joypad", "touch"]))
      .min(1)
      .optional()
      .describe('Event kinds to record. Default ["key", "mouse_button", "mouse_motion", "action", "joypad"].'),
    sources: z
      .enum(["all", "simulated", "device"])
      .default("all")
      .describe("all (default), simulated (only events sent by the input tools) or device (only real device events)."),
    max_events: z.number().int().min(1).max(100_000).default(20_000).describe("Stop after this many events. Default 20000."),
    max_duration_ms: z
      .number()
      .int()
      .min(1)
      .max(3_600_000)
      .default(600_000)
      .describe("Stop after this long. Default 600000 (10 minutes)."),
    restart: z.boolean().optional().describe("Drop a running recording and start again."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("start_recording", args, { timeoutMs: 30_000 }),
});

export const stopRecording = defineTool({
  name: "stop_recording",
  toolset: "input",
  status: "stable",
  title: "Stop recording and get the recording",
  description:
    "Ends the recording started with start_recording. The recording is returned inline when it has at most 2000 " +
    "events, and written to save_path when given (a .json file under res:// or user://); a larger recording " +
    "without save_path is written to res://.godot/mcp_max/input_recordings/ (the newest 20 are kept) and path " +
    "says where. discard drops it. No recording running is invalid_params. " +
    RECORDING_FORMAT +
    " Result: {events, duration_ms, frames, physics_ticks, ended_by (stop, max_events, max_duration_ms), inline, " +
    "path?, recording?, discarded?}. " +
    GAME_ERRORS,
  input: z.object({
    save_path: z.string().min(1).optional().describe("Write the recording to this .json file (res:// or user://)."),
    discard: z.boolean().optional().describe("Drop the recording instead of returning it."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("stop_recording", args, { timeoutMs: 60_000 }),
});

export const replayRecording = defineTool({
  name: "replay_recording",
  toolset: "input",
  status: "stable",
  title: "Replay an input recording in the running game",
  description:
    "Sends the events of a recording (from stop_recording, a file or an edited copy) to the running game again, " +
    "through the same path as the input tools. timing: physics_tick (default) sends each event so that it arrives " +
    "before the same physics tick as when it was recorded, counted from the start of the replay; this repeats a " +
    "physics-driven session (a platformer) most faithfully. frame keeps the process frame spacing, time the wall " +
    "clock spacing; both can shift an event by a physics tick, because process frames and physics ticks do not " +
    "line up the same way twice. What stays non-deterministic in any mode: randomness and timers in the game, " +
    "the frame rate, and physics that depends on frame timing. speed scales the pace (with physics_tick it also " +
    "scales Engine.time_scale during the replay). from / to replay an event range. checkpoints sample a property " +
    "at a time or event index and check it when equals is given. Everything the replay pressed is released at " +
    "the end, also after a failure. Refused while a recording or another replay runs. wait: false returns at once " +
    "and replays in the background. A game that stops or pauses ends the call with what was replayed and ended_by. " +
    "Result: {events_replayed, duration_ms, frames, physics_ticks, completed, timing, speed, checkpoints: [{at_ms " +
    "| at_event, node, property, value, equals?, passed?, at_frame}], released, held, source}. " +
    GAME_ERRORS,
  input: z.object({
    path: z.string().min(1).optional().describe("A recording file (.json under res:// or user://)."),
    recording: z.record(z.string(), z.unknown()).optional().describe("The recording object itself."),
    timing: z.enum(["physics_tick", "frame", "time"]).default("physics_tick").describe("The timing base. Default physics_tick."),
    speed: z.number().min(0.1).max(10).default(1).describe("Pace, 1 = as recorded."),
    from: z.number().int().min(0).optional().describe("First event index to replay."),
    to: z.number().int().min(0).optional().describe("Last event index to replay (inclusive)."),
    wait: z.boolean().default(true).describe("Return when the replay has ended (default), or at once."),
    checkpoints: z
      .array(
        z.object({
          at_ms: z.number().min(0).optional(),
          at_event: z.number().int().min(0).optional(),
          node: z.string().min(1),
          property: z.string().min(1),
          equals: z.unknown().optional(),
        }),
      )
      .max(200)
      .optional()
      .describe("Values to sample or check during the replay: at_ms (since the start) or at_event (after that event)."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    let duration = 600_000;
    const recording = args.recording as { duration_ms?: unknown } | undefined;
    if (recording && typeof recording.duration_ms === "number") duration = recording.duration_ms;
    const timeoutMs = args.wait === false ? 60_000 : Math.min(60_000 + (duration / (args.speed ?? 1)) * 1.5, 3_700_000);
    return ctx.editor.call<Record<string, unknown>>("replay_recording", args, { timeoutMs: args.path ? 3_700_000 : timeoutMs });
  },
});

export const INPUT_TOOLS = [
  simulateKey,
  simulateMouseClick,
  simulateMouseMove,
  simulateAction,
  simulateSequence,
  startRecording,
  stopRecording,
  replayRecording,
];
