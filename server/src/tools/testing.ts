import fs from "node:fs";
import { z } from "zod";
import { defineTool } from "./manifest.js";
import { imageMimeType, MAX_INLINE_IMAGE_BYTES, RichResult, type ImageBlock } from "./results.js";

/**
 * Testing tools: assertions on the running game, scripted playtests, stress
 * tests and a report of the runs of this editor session. The checks run
 * inside the game; failed assertions are normal results, not tool errors.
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
  "in the Godot debugger), game_exited (the game ended during the call), timeout.";

const GAME_PATHS =
  "Node paths are absolute from the root (\"/root/Main/Player\") or relative to the current scene (\"Player\").";

const waitMs = z
  .number()
  .int()
  .min(0)
  .max(60_000)
  .optional()
  .describe("Check again every frame until it passes or this time is up. Default 0 (check once).");

const checkSchema = z
  .object({
    property: z.string().min(1).optional(),
    equals: z.unknown().optional(),
    not_equals: z.unknown().optional(),
    greater: z.number().optional(),
    less: z.number().optional(),
    between: z.tuple([z.number(), z.number()]).optional(),
    approx: z.object({ value: z.unknown(), tolerance: z.number().min(0) }).optional(),
    matches: z.string().optional(),
    exists: z.boolean().optional(),
  })
  .passthrough();

const CHECKS =
  'A check is {"property", one of "equals", "not_equals", "greater", "less", "between": [low, high], "approx": ' +
  '{"value", "tolerance"} (numbers, vectors and colours, by distance), "matches" (a regular expression against ' +
  'the value as text), "exists" (true or false; without property it checks the node itself)}. property is a ' +
  'property path as elsewhere ("position:x", "hp", "material:albedo_color"); equals values are parsed for the ' +
  "property's type (\"Vector2(1, 2)\", [1, 2], {\"x\": 1, \"y\": 2}); floats and vectors compare approximately.";

export const assertNodeState = defineTool({
  name: "assert_node_state",
  toolset: "testing",
  status: "stable",
  title: "Assert the state of a node in the running game",
  description:
    "Checks properties of a node in the running game, and optionally its groups and visibility. " +
    CHECKS +
    " A failed assertion is a normal result with passed false (each check says expected, actual and why), not a " +
    "tool error; a missing node fails every check except exists: false. wait_ms retries every frame until all " +
    "pass. Malformed checks are invalid_params. Result: {passed, node, found, checks: [{property, expected, " +
    "actual, passed, reason?, difference? (approx)}], waited_ms}. " +
    GAME_PATHS +
    " " +
    GAME_ERRORS,
  input: z.object({
    node: z.string().min(1).describe("The node to check."),
    checks: z.array(checkSchema).max(100).optional().describe("Property checks; all must pass."),
    in_group: z.string().min(1).optional().describe("The node must be in this group."),
    visible: z.boolean().optional().describe("The node must be visible in the tree (true) or hidden (false)."),
    wait_ms: waitMs,
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("assert_node_state", args, { timeoutMs: 30_000 + (args.wait_ms ?? 0) }),
});

export const assertScreenText = defineTool({
  name: "assert_screen_text",
  toolset: "testing",
  status: "stable",
  title: "Assert that a text is shown in the running game",
  description:
    "Checks that a text is on screen (or, with absent, that it is not), without OCR: it walks the game's UI like " +
    "find_ui_elements (Label, RichTextLabel, buttons, OptionButton, LineEdit, TextEdit, SpinBox, ProgressBar, " +
    "ItemList, Tree and tab items, Label3D through the camera) and counts only text that is on screen (inside the " +
    "viewport, visible, not clipped). Covered text still counts and carries covered_by. Text drawn by scripts in " +
    "_draw or inside textures is not found; searched and not_searched in the result say so. text is a " +
    "case-insensitive substring; exact: the whole text, case-sensitive; regex: a regular expression. region " +
    "limits the search to [x, y, width, height] in viewport coordinates. wait_ms retries every frame. A failed " +
    "check is a normal result with passed false, a message, and the texts on screen (up to 50). Result: {passed, " +
    "text, matches: [{path, type, text, rect, item?, covered_by?, placeholder?, kind?}], visible_texts? (when it " +
    "fails), message?, waited_ms, searched, not_searched, absent?, region?}. " +
    GAME_ERRORS,
  input: z.object({
    text: z.string().min(1).describe("The text to look for."),
    exact: z.boolean().optional().describe("Match the whole text, case-sensitive."),
    regex: z.boolean().optional().describe("text is a regular expression."),
    absent: z.boolean().optional().describe("Pass when the text is not shown."),
    region: z
      .tuple([z.number(), z.number(), z.number(), z.number()])
      .optional()
      .describe("Only text overlapping this [x, y, width, height] viewport rectangle."),
    wait_ms: waitMs,
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("assert_screen_text", args, { timeoutMs: 30_000 + (args.wait_ms ?? 0) }),
});

const scenarioStep = z
  .object({
    assert_node: z.record(z.string(), z.unknown()).optional(),
    assert_text: z.union([z.string().min(1), z.record(z.string(), z.unknown())]).optional(),
    click_text: z.union([z.string().min(1), z.record(z.string(), z.unknown())]).optional(),
    navigate: z.record(z.string(), z.unknown()).optional(),
    set: z.object({ node: z.string().min(1), property: z.string().min(1), value: z.unknown() }).optional(),
    call: z.object({ node: z.string().min(1), method: z.string().min(1), args: z.array(z.unknown()).optional() }).optional(),
    screenshot: z.union([z.string().min(1), z.literal(true)]).optional(),
    speed: z.number().min(0).max(100).optional(),
  })
  .passthrough();

interface ScenarioResult {
  steps?: Array<{ result?: Record<string, unknown> }>;
  screenshots?: Array<{ path: string; absolute_path?: string }>;
  [key: string]: unknown;
}

function stripFile(shot: Record<string, unknown>): Record<string, unknown> {
  const { absolute_path: _file, ...rest } = shot;
  return rest;
}

export const runTestScenario = defineTool({
  name: "run_test_scenario",
  toolset: "testing",
  status: "stable",
  title: "Run a scripted playtest in the game",
  description:
    "Runs a playtest: up to 500 steps inside the game, one after the other, and stores the result for " +
    "get_test_report. Steps: every simulate_sequence step ({\"key\"}, {\"action\"}, {\"click\"}, {\"move\"}, " +
    "{\"wait_ms\"}, {\"wait_frames\"}, {\"wait_for\"}), plus {\"assert_node\": {node, checks, in_group?, visible?, " +
    "wait_ms?}} (as assert_node_state), {\"assert_text\": \"text\" | {text, exact?, regex?, absent?, region?, " +
    "wait_ms?}} (as assert_screen_text), {\"click_text\": \"text\" | {text, exact?, type?, index?, wait_ms?}} (as " +
    "click_button_by_text), {\"navigate\": {node, target, method?, actions?, arrive_distance?, timeout_ms?}} (as " +
    "navigate_to; not arriving fails the step), {\"set\": {node, property, value}}, {\"call\": {node, method, " +
    "args?}}, {\"screenshot\": \"label\"} (skipped in a headless game), {\"speed\": n} (Engine.time_scale, restored " +
    "at the end). Every step is checked before the first runs. The game: scene starts that scene (restarting a " +
    "running game); without scene, the running game is used, or the main scene is started when none runs. " +
    "stop_game_after (default: true when the tool started the game) stops it at the end. Errors the game logs " +
    "during a step (script errors, push_error) fail that step with code script_error; a script error that stops " +
    "the game in the debugger is continued so the run can finish, and is reported in errors. stop_on_failure " +
    "(default true) ends the run at the first failed step. screenshot_on_failure (default true when the game is " +
    "windowed) saves the frame of a failed step. Everything pressed is released at the end. Result: {name, " +
    "passed, completed, steps: [{index, kind, ok, duration_ms, at_ms, frame, result | failure: {code, message, " +
    "data?}, screenshot?}], failed_step?, failure?, duration_ms, errors: [{message, file, line, function}], " +
    "screenshots, scene, started_game, stopped_game, id} plus the screenshots as images. " +
    GAME_ERRORS,
  input: z.object({
    name: z.string().min(1).describe("Name of the playtest, for the report."),
    scene: z.string().min(1).optional().describe("Start this scene first (res:// path)."),
    steps: z.array(scenarioStep).min(1).max(500).describe("The steps, in order."),
    stop_on_failure: z.boolean().default(true).describe("End at the first failed step. Default true."),
    timeout_ms: z
      .number()
      .int()
      .min(1000)
      .max(900_000)
      .default(120_000)
      .describe("Give up after this long. Default 120000."),
    stop_game_after: z.boolean().optional().describe("Stop the game at the end. Default: when the tool started it."),
    screenshot_on_failure: z.boolean().optional().describe("Save a screenshot of a failed step. Default: when windowed."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => {
    const result = await ctx.editor.call<ScenarioResult>("run_test_scenario", args, {
      timeoutMs: 120_000 + (args.timeout_ms ?? 120_000),
    });
    const images: ImageBlock[] = [];
    const notInlined: string[] = [];
    for (const shot of result.screenshots ?? []) {
      const file = shot.absolute_path;
      if (!file || !fs.existsSync(file)) continue;
      const bytes = await fs.promises.readFile(file);
      if (bytes.length > MAX_INLINE_IMAGE_BYTES || images.length >= 8) notInlined.push(shot.path);
      else images.push({ data: bytes.toString("base64"), mimeType: imageMimeType(file) });
    }
    const steps = (result.steps ?? []).map((step) =>
      step.result && typeof step.result.absolute_path === "string" ? { ...step, result: stripFile(step.result) } : step,
    );
    const structured: Record<string, unknown> = {
      ...result,
      steps,
      screenshots: (result.screenshots ?? []).map((shot) => stripFile(shot)),
    };
    if (notInlined.length > 0) structured.not_inlined = notInlined;
    return images.length > 0 ? new RichResult(structured, images) : structured;
  },
});

export const runStressTest = defineTool({
  name: "run_stress_test",
  toolset: "testing",
  status: "stable",
  title: "Stress the running game and measure it",
  description:
    "Runs the game under load for duration_ms and measures it: random input (actions: {names?, keys?, rate " +
    "(presses per second, default 10), hold_ms (default 100)}; names default to the game's own input actions) " +
    "from a seeded generator, and/or spawn: {scene, count, parent?, area?, over_ms?} instances of a scene (in a " +
    "random spot of area: [x, y, w, h] in 2D or [x, y, z, w, h, d] in 3D; spread over over_ms, all at once by " +
    "default; removed at the end unless keep_spawned). Measured: the time between process frames (percentiles), " +
    "physics process time, static memory, objects, nodes, orphan nodes and draw calls from the Performance " +
    "monitors every sample_interval_frames frames; the measuring itself costs microseconds per frame. A headless " +
    "game draws nothing (draw calls 0) and runs unthrottled, so its fps is not a windowed game's. budget: " +
    "{fps_min?, frame_ms_p95?, memory_mb?, nodes_max?, orphans_max?}; a violation fails the run, as do game " +
    "errors during it. Reproducible given the seed as far as the game is. Stored for get_test_report. Result: " +
    "{passed, completed, duration_ms, frames, fps: {avg, min, p5}, frame_ms: {avg, p50, p95, p99, max}, " +
    "physics_ms: {avg, max}, memory: {start, end, peak, unit: MB}, nodes, objects, orphans: {start, end, peak}, " +
    "draw_calls: {avg, max}, samples, seed, spawned, spawned_removed, inputs, headless, errors, budget: {passed, " +
    "violations: [{budget, limit, actual, message}], limits}, name, id}. " +
    GAME_ERRORS,
  input: z.object({
    name: z.string().min(1).optional().describe('Name for the report. Default "stress test".'),
    duration_ms: z.number().int().min(100).max(300_000).default(5000).describe("How long. Default 5000."),
    actions: z
      .object({
        names: z.array(z.string().min(1)).optional(),
        keys: z.array(z.string().min(1)).optional(),
        rate: z.number().positive().max(120).optional(),
        hold_ms: z.number().int().min(0).max(5000).optional(),
        seed: z.number().int().optional(),
      })
      .optional()
      .describe("Random input."),
    spawn: z
      .object({
        scene: z.string().min(1),
        count: z.number().int().min(1).max(5000),
        parent: z.string().min(1).optional(),
        area: z.array(z.number()).optional(),
        over_ms: z.number().int().min(0).max(300_000).optional(),
      })
      .optional()
      .describe("Instance a scene many times."),
    seed: z.number().int().optional().describe("Seed of the random input. Default: random (reported)."),
    sample_interval_frames: z.number().int().min(1).max(600).default(10).describe("Read the monitors every n frames. Default 10."),
    budget: z
      .object({
        fps_min: z.number().optional(),
        frame_ms_p95: z.number().optional(),
        memory_mb: z.number().optional(),
        nodes_max: z.number().optional(),
        orphans_max: z.number().optional(),
      })
      .optional()
      .describe("Limits that fail the run."),
    keep_spawned: z.boolean().optional().describe("Leave the spawned instances in the game."),
    instance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) =>
    ctx.editor.call<Record<string, unknown>>("run_stress_test", args, {
      timeoutMs: 60_000 + (args.duration_ms ?? 5000) * 2,
    }),
});

export const getTestReport = defineTool({
  name: "get_test_report",
  toolset: "testing",
  status: "stable",
  title: "Get the report of the playtests and stress tests",
  description:
    "Reports the scenarios (run_test_scenario) and stress tests (run_stress_test) run in this editor session: " +
    "totals, every run with its steps, failures (step, code, message), game errors and screenshot paths. Kept by " +
    "the editor plugin, so it survives game restarts (not an editor restart). format json (default: runs as " +
    "data), markdown or junit (JUnit XML: a testsuite per run, a testcase per step or budget); save_path writes " +
    "it to a file (.json, .md or .xml under res:// or user://). last keeps only the newest n runs; clear empties " +
    "the store after reporting. Result: {format, totals: {runs, passed, failed, scenarios, stress_tests, steps, " +
    "failed_steps}, generated_at, runs? (json), report? (markdown, junit text), path?, cleared?}.",
  input: z.object({
    format: z.enum(["json", "markdown", "junit"]).default("json").describe("json (default), markdown or junit."),
    save_path: z.string().min(1).optional().describe("Write the report to this file."),
    clear: z.boolean().optional().describe("Empty the store after reporting."),
    last: z.number().int().min(0).max(500).optional().describe("Only the newest n runs."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_test_report", args, { timeoutMs: 60_000 }),
});

export const TESTING_TOOLS = [assertNodeState, assertScreenText, runTestScenario, runStressTest, getTestReport];
