import fs from "node:fs";
import path from "node:path";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { parseConfigFile } from "../headless/config-file.js";
import {
  baseResult,
  cancelledError,
  changedFiles,
  checkResPath,
  editorMayBeOpen,
  messageJson,
  newToken,
  projectDir,
  requireGodot,
  rescanEditor,
  runEnv,
  runFolder,
  searchGodot,
  snapshot,
  toAbsolute,
  toResPath,
} from "../headless/context.js";
import { notFoundError, templatesDir } from "../headless/executable.js";
import { readExportPresets, missingTemplates, KNOWN_PLATFORMS } from "../headless/export-presets.js";
import { parseJUnit } from "../headless/junit.js";
import { runGodotProcess, type RunOutcome } from "../headless/process.js";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Headless tools: Godot started by the server itself, with no editor needed.
 * Runs use --headless (no window, the dummy audio driver), never --editor,
 * and never load the plugin's server side, so they leave the endpoint file
 * of an open editor alone. Scenes and code run under the addon's runner
 * script (addons/godot_mcp_max/headless/runner.gd), which counts frames,
 * captures properties and hands results back on marked stdout lines.
 */

export const RUNNER = "res://addons/godot_mcp_max/headless/runner.gd";
const DEFAULT_TIMEOUT_MS = 60_000;
const MAX_TIMEOUT_MS = 600_000;
const GUT_TIMEOUT_MS = 300_000;
const MAX_CODE_CHARS = 1 << 20;

const timeoutMs = (dflt: number) =>
  z
    .number()
    .int()
    .min(1_000)
    .max(MAX_TIMEOUT_MS)
    .optional()
    .describe(`Wall-clock limit in milliseconds (1000 to ${MAX_TIMEOUT_MS}, default ${dflt}); the run is stopped by pid when it is over, and the result says timed_out.`);

const userArgs = z
  .array(z.string().max(4096))
  .max(64)
  .optional()
  .describe("Arguments passed after --, read with OS.get_cmdline_user_args().");

const BASE_DOC =
  "Run results have exit_code, signal?, timed_out, duration_ms, command (secrets masked), output {stdout, stderr, truncated (start and end kept)}, errors [{severity, message, file?, line?, function?}] parsed from the output, warnings (count), godot {path, version}, editor {connected, rescanned}.";

function headlessArgs(project: string): string[] {
  return ["--headless", "--audio-driver", "Dummy", "--path", project];
}

function requireRunner(project: string): void {
  if (!fs.existsSync(path.join(project, "addons", "godot_mcp_max", "headless", "runner.gd"))) {
    throw new GodotError(
      "addon_missing",
      `${RUNNER} is not in the project; scene and code runs need the godot_mcp_max addon folder.`,
      "Copy addons/godot_mcp_max into the project (the plugin does not have to be enabled for headless runs).",
    );
  }
}

/** The main scene of project.godot, or null. */
function mainScene(project: string): string | null {
  try {
    const sections = parseConfigFile(fs.readFileSync(path.join(project, "project.godot"), "utf8"));
    const value = sections.get("application")?.get("run/main_scene");
    return typeof value === "string" && value !== "" ? value : null;
  } catch {
    return null;
  }
}

function writeRunFile(dir: string, config: Record<string, unknown>): string {
  const file = path.join(dir, "run.json");
  fs.writeFileSync(file, JSON.stringify(config), { mode: 0o600 });
  return file;
}

/** Runs Godot, snapshotting the project around it when an editor may be open. */
async function runAndRescan(
  ctx: ToolContext,
  project: string,
  spec: Parameters<typeof runGodotProcess>[0],
  alwaysRescan = false,
): Promise<{ outcome: RunOutcome; editor: Record<string, unknown>; changed: string[] }> {
  const watch = editorMayBeOpen(ctx);
  const before = watch ? snapshot(project) : null;
  const outcome = await runGodotProcess({ ...spec, signal: ctx.signal });
  if (outcome.cancelled) throw cancelledError();
  const changed = before ? changedFiles(project, before, snapshot(project)) : [];
  const editor = await rescanEditor(ctx, alwaysRescan || changed.length > 0);
  return { outcome, editor, changed };
}

/** On a fresh checkout (no .godot folder) runs the import first, as the editor would. */
async function importIfFresh(ctx: ToolContext, project: string, exePath: string): Promise<boolean> {
  if (fs.existsSync(path.join(project, ".godot"))) return false;
  const outcome = await runGodotProcess({
    executable: exePath,
    args: ["--headless", "--path", project, "--import"],
    cwd: project,
    env: runEnv(ctx),
    timeoutMs: MAX_TIMEOUT_MS,
    signal: ctx.signal,
  });
  if (outcome.cancelled) throw cancelledError();
  return true;
}

// --- get_godot_executable ------------------------------------------------------------------

export const getGodotExecutable = defineTool({
  name: "get_godot_executable",
  toolset: "headless",
  status: "stable",
  title: "Get the Godot executable",
  description:
    "Finds the Godot executable the headless and export tools use, with no editor needed. Order: the server's " +
    "--godot argument, GODOT_BIN then GODOT, the connected editor's executable, the editor's endpoint file, " +
    "godot/godot4/Godot on PATH, the usual install places. Result: {path, version (\"4.7.2-stable\"), " +
    "version_full, version_parts {major, minor, patch, status, build, hash, dotnet}, source (argument, " +
    "environment, editor, endpoint, path, default_location), variable?, dotnet, export_templates {installed, " +
    "path, missing_for?: [presets whose release templates are missing]}, candidates [other executables found], " +
    "searched}. The result is cached for the server; refresh: true searches again. Error godot_not_found lists " +
    "every place searched and how to set the path.",
  input: z.object({
    refresh: z.boolean().optional().describe("Search again instead of using the cached result."),
  }),
  handler: async (args, ctx) => {
    const result = await searchGodot(ctx, args.refresh === true);
    if (!result.found) throw notFoundError(result);
    const exe = result.found;
    const dir = templatesDir(exe, { env: ctx.config.env, platform: process.platform });
    const installed = fs.existsSync(dir) && fs.readdirSync(dir).length > 0;
    const templates: Record<string, unknown> = { installed, path: dir };
    try {
      const project = projectDir(ctx);
      const presets = readExportPresets(project);
      const missingFor: string[] = [];
      for (const preset of presets.presets) {
        if (!KNOWN_PLATFORMS.includes(preset.platform)) continue;
        if (missingTemplates(preset, "release", dir, project).missing.length > 0) missingFor.push(preset.name);
      }
      if (presets.exists) templates.missing_for = missingFor;
    } catch {
      // No project or an unreadable preset file: no per-preset answer.
    }
    const out: Record<string, unknown> = {
      path: exe.path,
      version: exe.version,
      version_full: exe.version_full,
      version_parts: exe.version_parts,
      source: exe.source,
      dotnet: exe.dotnet,
      export_templates: templates,
      candidates: result.candidates,
      searched: result.searched,
    };
    if (exe.variable) out.variable = exe.variable;
    return out;
  },
});

// --- run_headless_scene --------------------------------------------------------------------

const captureSchema = z
  .object({
    properties: z
      .array(
        z.object({
          path: z.string().min(1).describe('Node path: relative to the scene root ("." is the root, "Player/Sprite") or absolute ("/root/Game").'),
          property: z.string().min(1).describe('Property, with sub-properties after ":" ("position:x").'),
        }),
      )
      .min(1)
      .max(100),
    at: z
      .union([z.literal("end"), z.array(z.number().int().min(1).max(10_000_000)).min(1).max(100)])
      .optional()
      .describe('"end" (default): the last frame before the run ends; or frame numbers (1 is the first frame).'),
  })
  .describe("Properties to read while the scene runs, through the runner script (the project is not changed).");

export const runHeadlessScene = defineTool({
  name: "run_headless_scene",
  toolset: "headless",
  status: "stable",
  title: "Run a scene headless",
  description:
    "Runs a scene in a separate headless Godot process (no window, no sound), with no editor needed, and " +
    "returns what it printed and the errors it logged. scene: res:// or uid:// path, default the main scene. " +
    "Stop it after frames (process frames) or seconds (game time, the sum of frame deltas); without either it " +
    "runs until it quits or timeout_ms is over (then timed_out: true and the process is stopped by pid). " +
    "fixed_fps passes --fixed-fps (frames do not wait for real time). capture reads node properties at given " +
    "frames or at the end. args go after --, env adds environment variables. " +
    BASE_DOC +
    " Plus frames_run, ended (frames, seconds, quit, timeout, error), captured? {frames: [{frame, values: " +
    "[{path, property, value | error}]}], end?: {frame, values}}, files_changed? (files the run wrote into the " +
    "project). The scene runs under the addon's runner script as the main loop; a custom main loop of the " +
    "project is not used.",
  input: z.object({
    scene: z.string().min(1).optional().describe("Scene to run (res:// or uid://). Default: the main scene."),
    frames: z.number().int().min(1).max(10_000_000).optional().describe("Quit after this many frames."),
    seconds: z.number().positive().max(86_400).optional().describe("Quit after this much game time."),
    timeout_ms: timeoutMs(DEFAULT_TIMEOUT_MS),
    args: userArgs,
    fixed_fps: z.number().int().min(1).max(1000).optional().describe("Run at this fixed frame rate (--fixed-fps)."),
    capture: captureSchema.optional(),
    env: z.record(z.string().regex(/^[A-Za-z_][A-Za-z0-9_]*$/), z.string().max(32_768)).optional().describe("Extra environment variables (values are masked in the result)."),
  }),
  handler: async (args, ctx) => {
    const project = projectDir(ctx);
    requireRunner(project);
    let scene = args.scene ?? mainScene(project);
    if (!scene) {
      throw new GodotError("invalid_params", "No scene given and the project has no main scene.", "Pass scene, or set application/run/main_scene.");
    }
    scene = checkResPath(scene, "scene");
    if (scene.startsWith("res://") && !fs.existsSync(toAbsolute(project, scene, "scene"))) {
      throw new GodotError("not_found", `No scene at ${scene}.`, "Check the path with search_files or get_filesystem_tree.");
    }
    const exe = await requireGodot(ctx);
    const imported = await importIfFresh(ctx, project, exe.path);
    const token = newToken();
    const folder = runFolder();
    try {
      const at = args.capture?.at ?? "end";
      const runFile = writeRunFile(folder.dir, {
        token,
        mode: "scene",
        scene,
        frames: args.frames ?? 0,
        seconds: args.seconds ?? 0,
        capture: args.capture?.properties ?? [],
        capture_frames: Array.isArray(at) ? at : [],
        capture_end: args.capture !== undefined && at === "end",
        watch_stdin: true,
      });
      const godotArgs = [...headlessArgs(project)];
      if (args.fixed_fps !== undefined) godotArgs.push("--fixed-fps", String(args.fixed_fps));
      godotArgs.push("-s", RUNNER);
      if (args.args && args.args.length > 0) godotArgs.push("--", ...args.args);
      const userEnv = args.env ?? {};
      const { outcome, editor, changed } = await runAndRescan(ctx, project, {
        executable: exe.path,
        args: godotArgs,
        cwd: project,
        env: { ...runEnv(ctx, userEnv), GODOT_MCP_MAX_RUN: runFile },
        timeoutMs: args.timeout_ms ?? DEFAULT_TIMEOUT_MS,
        markerToken: token,
        watchStdin: true,
      });
      const result = baseResult(outcome, exe, godotArgs, undefined, Object.values(userEnv));
      const resultEvent = outcome.events.find((e) => e.event === "result");
      const errorEvent = outcome.events.find((e) => e.event === "error");
      result.frames_run = typeof resultEvent?.frames_run === "number" ? resultEvent.frames_run : 0;
      result.ended = outcome.timedOut ? "timeout" : errorEvent ? "error" : typeof resultEvent?.reason === "string" ? resultEvent.reason : "crash";
      if (errorEvent) result.run_error = errorEvent.message;
      if (args.capture) {
        const captured: Record<string, unknown> = {
          frames: outcome.events.filter((e) => e.event === "capture").map((e) => ({ frame: e.frame, values: e.values })),
        };
        if (resultEvent?.end) captured.end = resultEvent.end;
        result.captured = captured;
      }
      if (imported) result.imported_first = true;
      if (changed.length > 0) result.files_changed = changed.slice(0, 200);
      result.editor = editor;
      return result;
    } finally {
      folder.cleanup();
    }
  },
});

// --- run_headless_script -------------------------------------------------------------------

/** Lines of the code: messages in the wrapper are moved to the caller's line numbers. */
function mapToCode(
  outcome: RunOutcome,
  snippetPath: string,
  offset: number,
  codeLines: number,
): Array<Record<string, unknown>> {
  const clamp = (line: number): number => Math.min(Math.max(line - offset, 1), Math.max(codeLines, 1));
  // Godot 4.5 reports errors of the compiled snippet under its in-memory
  // name ("gdscript://<id>.gd") instead of the path it was given; the
  // snippet is the only in-memory script of a run.
  const isSnippet = (file: string | undefined): boolean => file === snippetPath || /^gdscript:\/\/-?\d+\.gd$/.test(file ?? "");
  return outcome.messages.map((m) => {
    const out = messageJson(m);
    const inCode = isSnippet(m.file) ? m : undefined;
    const frame = !inCode ? m.backtrace?.find((f) => isSnippet(f.file)) : undefined;
    if (inCode) {
      out.file = "<code>";
      out.line = clamp(m.line ?? 0);
    } else if (frame) {
      out.file = "<code>";
      out.line = clamp(frame.line);
      out.function = frame.function;
      if (m.file) out.source = `${m.file}:${m.line ?? 0}`;
    }
    if (out.function === "__mcp_body") out.function = "<code>";
    return out;
  });
}

export const runHeadlessScript = defineTool({
  name: "run_headless_script",
  toolset: "headless",
  status: "stable",
  title: "Run GDScript headless",
  description:
    "Runs GDScript in a separate headless Godot process on the project, with no editor needed. code: the body of " +
    "a function (as execute_editor_script takes it); `tree` is the SceneTree and `args` the user arguments; " +
    "return a value to get it back in result (encoded as in Values.md); await works. It runs after the " +
    "autoloads are ready (load_autoloads: false takes them out before they enter the tree). script: instead, a " +
    "res:// script that extends SceneTree or MainLoop, run as the main loop (-s). " +
    BASE_DOC +
    " Plus success, result? and result_type? (code only), prints (the lines printed while the code ran), " +
    "compile_error? (true when the code does not compile; errors carry lines of the code, file \"<code>\", and " +
    "exit_code is 1), load_failed? (the script did not load: Godot may exit with 0 then, so check success), " +
    "files_changed?. The code is written to a temp file outside the project and removed.",
  input: z.object({
    code: z.string().min(1).max(MAX_CODE_CHARS).optional().describe("GDScript function body to run."),
    script: z.string().min(1).optional().describe("res:// path of a SceneTree or MainLoop script to run instead."),
    args: userArgs,
    timeout_ms: timeoutMs(DEFAULT_TIMEOUT_MS),
    load_autoloads: z.boolean().optional().describe("Keep the project's autoloads (default true). code only."),
  }),
  handler: async (args, ctx) => {
    if ((args.code === undefined) === (args.script === undefined)) {
      throw new GodotError("invalid_params", "Pass exactly one of code and script.");
    }
    const project = projectDir(ctx);
    const godotArgs = [...headlessArgs(project)];
    if (args.script !== undefined) {
      if (args.load_autoloads === false) {
        throw new GodotError(
          "invalid_params",
          "load_autoloads: false works with code only: a script run as the main loop gets the project's autoloads before it starts.",
          "Pass the script's code as code instead, or leave load_autoloads out.",
        );
      }
      const script = checkResPath(args.script, "script");
      if (script.startsWith("res://") && !fs.existsSync(toAbsolute(project, script, "script"))) {
        throw new GodotError("not_found", `No script at ${script}.`);
      }
      const exe = await requireGodot(ctx);
      const imported = await importIfFresh(ctx, project, exe.path);
      godotArgs.push("-s", script);
      if (args.args && args.args.length > 0) godotArgs.push("--", ...args.args);
      const { outcome, editor, changed } = await runAndRescan(ctx, project, {
        executable: exe.path,
        args: godotArgs,
        cwd: project,
        env: runEnv(ctx),
        timeoutMs: args.timeout_ms ?? DEFAULT_TIMEOUT_MS,
      });
      const result = baseResult(outcome, exe, godotArgs);
      const scriptFile = script.startsWith("res://") ? toAbsolute(project, script, "script") : script;
      const loadFailed = outcome.messages.some(
        (m) => m.severity === "error" && /^Failed to load script/.test(m.message) && (m.message.includes(script) || m.message.includes(scriptFile)),
      );
      result.success = outcome.exitCode === 0 && !outcome.timedOut && !loadFailed;
      if (loadFailed) result.load_failed = true;
      result.prints = outcome.stdoutLines.filter((l) => !(l.n === 0 && /^Godot Engine v/.test(l.text))).map((l) => l.text).filter((t, i, all) => !(i === 0 && t === "" && all.length > 0));
      if (imported) result.imported_first = true;
      if (changed.length > 0) result.files_changed = changed.slice(0, 200);
      result.editor = editor;
      return result;
    }
    requireRunner(project);
    const code = args.code as string;
    const exe = await requireGodot(ctx);
    const imported = await importIfFresh(ctx, project, exe.path);
    const token = newToken();
    const folder = runFolder();
    try {
      const codeFile = path.join(folder.dir, "code.gd");
      fs.writeFileSync(codeFile, code, { mode: 0o600 });
      const runFile = writeRunFile(folder.dir, {
        token,
        mode: "code",
        code_file: codeFile,
        load_autoloads: args.load_autoloads !== false,
        watch_stdin: true,
      });
      godotArgs.push("-s", RUNNER);
      if (args.args && args.args.length > 0) godotArgs.push("--", ...args.args);
      const { outcome, editor, changed } = await runAndRescan(ctx, project, {
        executable: exe.path,
        args: godotArgs,
        cwd: project,
        env: { ...runEnv(ctx), GODOT_MCP_MAX_RUN: runFile },
        timeoutMs: args.timeout_ms ?? DEFAULT_TIMEOUT_MS,
        markerToken: token,
        watchStdin: true,
      });
      const started = outcome.events.find((e) => e.event === "started");
      const compileFailed = outcome.events.find((e) => e.event === "compile_failed");
      const resultEvent = outcome.events.find((e) => e.event === "result");
      const info = started ?? compileFailed ?? resultEvent;
      const offset = typeof info?.offset === "number" ? info.offset : 0;
      const snippetPath = typeof info?.path === "string" ? info.path : "res://.godot/mcp_max/headless/snippet.gd";
      const codeLines = code.replace(/\r\n?/g, "\n").split("\n").length;
      const messages = mapToCode(outcome, snippetPath, offset, codeLines);
      const result = baseResult(outcome, exe, godotArgs, messages);
      const codeErrors = messages.some((m) => m.severity === "error" && m.file === "<code>");
      result.success = outcome.exitCode === 0 && !outcome.timedOut && resultEvent !== undefined && !codeErrors;
      if (resultEvent) {
        result.result = resultEvent.result ?? null;
        result.result_type = resultEvent.type;
      }
      if (compileFailed) result.compile_error = true;
      const from = started?._line ?? 0;
      const to = resultEvent?._line ?? Number.POSITIVE_INFINITY;
      result.prints = started ? outcome.stdoutLines.filter((l) => l.n >= from && l.n < to).map((l) => l.text) : [];
      if (imported) result.imported_first = true;
      if (changed.length > 0) result.files_changed = changed.slice(0, 200);
      result.editor = editor;
      return result;
    } finally {
      folder.cleanup();
    }
  },
});

// --- run_gut_tests -------------------------------------------------------------------------

const GUT_CMDLN = "res://addons/gut/gut_cmdln.gd";

function lineOf(message: string): number | undefined {
  const m = /at line (\d+)/.exec(message);
  return m ? Number(m[1]) : undefined;
}

/** Totals GUT prints at the end ("Asserts  3/4"), for what the JUnit file does not hold. */
function gutTotals(stdout: string): Record<string, number> {
  const out: Record<string, number> = {};
  const block = stdout.slice(stdout.lastIndexOf("Totals"));
  const pick = (label: string, key: string): void => {
    const m = new RegExp(`^${label}\\s+(\\d+)(?:/(\\d+))?`, "m").exec(block);
    if (m) {
      out[key] = Number(m[1]);
      if (m[2] !== undefined) out[`${key}_total`] = Number(m[2]);
    }
  };
  pick("Scripts", "scripts");
  pick("Tests", "tests");
  pick("Passing Tests", "passing");
  pick("Failing Tests", "failing");
  pick("Risky/Pending", "risky_pending");
  pick("Asserts", "asserts");
  return out;
}

export const runGutTests = defineTool({
  name: "run_gut_tests",
  toolset: "headless",
  status: "stable",
  title: "Run GUT tests",
  description:
    "Runs the project's GUT unit tests (res://addons/gut, GUT 9.5+ on Godot 4.5+) in a separate headless Godot " +
    "process, with no editor needed, and reads GUT's JUnit report. dir/dirs: test folders (default res://test " +
    "and res://tests, or what .gutconfig.json says); include_subdirs (default true); file: one test script; " +
    "test: only tests whose name contains this text; inner_class: only inner classes whose name contains it; " +
    "config: a .gutconfig.json (default res://.gutconfig.json when it exists); junit_path: keep the JUnit XML " +
    "there (res:// or absolute; default a temp file that is removed). " +
    BASE_DOC +
    " Plus success, summary {scripts, tests, passing, failing, pending, risky, asserts}, failures [{script, " +
    "inner_class?, test, message, line?}], pending [{script, inner_class?, test, message}], risky [{script, " +
    "inner_class?, test}], junit_path (null when not kept). Error gut_not_installed when res://addons/gut is " +
    "missing.",
  input: z.object({
    dir: z.string().min(1).optional().describe("Test folder (res://)."),
    dirs: z.array(z.string().min(1)).min(1).max(50).optional().describe("Test folders (res://)."),
    file: z.string().min(1).optional().describe("One test script (res://); dir and dirs are then ignored."),
    test: z.string().min(1).optional().describe("Run only tests whose name contains this (GUT -gunit_test_name)."),
    inner_class: z.string().min(1).optional().describe("Run only inner test classes whose name contains this."),
    include_subdirs: z.boolean().optional().describe("Also search subfolders of the test folders (default true)."),
    config: z.string().min(1).optional().describe("A .gutconfig.json (res:// or absolute)."),
    timeout_ms: timeoutMs(GUT_TIMEOUT_MS),
    junit_path: z.string().min(1).optional().describe("Where to keep the JUnit XML report."),
  }),
  handler: async (args, ctx) => {
    const project = projectDir(ctx);
    if (!fs.existsSync(path.join(project, "addons", "gut", "gut_cmdln.gd"))) {
      throw new GodotError(
        "gut_not_installed",
        `GUT is not installed: ${GUT_CMDLN} does not exist.`,
        "Install GUT into res://addons/gut: from the Asset Library (search \"GUT\") or from https://github.com/bitwes/Gut/releases (GUT 9.7.x for Godot 4.7, 9.6.x for 4.6, 9.5.x for 4.5), then open the project in the editor once so its classes are registered.",
      );
    }
    const godotArgs = [...headlessArgs(project), "-s", GUT_CMDLN, "-gexit"];
    if (args.config !== undefined) {
      const config = toAbsolute(project, args.config, "config");
      if (!fs.existsSync(config)) throw new GodotError("not_found", `No GUT config at ${args.config}.`);
      godotArgs.push(`-gconfig=${toResPath(project, config)}`);
    }
    const hasConfig = args.config !== undefined || fs.existsSync(path.join(project, ".gutconfig.json"));
    if (args.file !== undefined) {
      const file = checkResPath(args.file, "file");
      if (!fs.existsSync(toAbsolute(project, file, "file"))) throw new GodotError("not_found", `No test script at ${file}.`);
      godotArgs.push("-gdir=", `-gtest=${file}`);
    } else {
      let dirs = [...(args.dir ? [args.dir] : []), ...(args.dirs ?? [])];
      if (dirs.length === 0 && !hasConfig) {
        dirs = ["res://test", "res://tests"].filter((d) => fs.existsSync(toAbsolute(project, d, "dir")));
        if (dirs.length === 0) {
          throw new GodotError(
            "invalid_params",
            "No test folder given, no .gutconfig.json, and neither res://test nor res://tests exists.",
            "Pass dir (or dirs), file, or config.",
          );
        }
      }
      for (const dir of dirs) {
        checkResPath(dir, "dir");
        if (dir.includes(",")) throw new GodotError("invalid_params", `A test folder cannot contain a comma: ${dir}.`);
        if (!fs.existsSync(toAbsolute(project, dir, "dir"))) throw new GodotError("not_found", `No folder at ${dir}.`);
      }
      if (dirs.length > 0) godotArgs.push(`-gdir=${dirs.join(",")}`);
      if (args.include_subdirs !== false) godotArgs.push("-ginclude_subdirs");
    }
    if (args.test !== undefined) godotArgs.push(`-gunit_test_name=${args.test}`);
    if (args.inner_class !== undefined) godotArgs.push(`-ginner_class=${args.inner_class}`);
    const exe = await requireGodot(ctx);
    const imported = await importIfFresh(ctx, project, exe.path);
    const folder = runFolder();
    try {
      const junitFile = args.junit_path !== undefined ? toAbsolute(project, args.junit_path, "junit_path") : path.join(folder.dir, "junit.xml");
      fs.mkdirSync(path.dirname(junitFile), { recursive: true });
      if (fs.existsSync(junitFile)) fs.rmSync(junitFile);
      godotArgs.push(`-gjunit_xml_file=${junitFile}`);
      const { outcome, editor, changed } = await runAndRescan(ctx, project, {
        executable: exe.path,
        args: godotArgs,
        cwd: project,
        env: runEnv(ctx),
        timeoutMs: args.timeout_ms ?? GUT_TIMEOUT_MS,
      });
      const result = baseResult(outcome, exe, godotArgs);
      const totals = gutTotals(outcome.stdout);
      if (fs.existsSync(junitFile)) {
        const report = parseJUnit(fs.readFileSync(junitFile, "utf8"));
        const count = (status: string): number => report.cases.filter((c) => c.status === status).length;
        const where = (c: (typeof report.cases)[number]) => ({ script: c.script, ...(c.inner_class ? { inner_class: c.inner_class } : {}), test: c.test });
        result.summary = {
          scripts: report.suites,
          tests: report.cases.length,
          passing: count("pass"),
          failing: count("fail") + count("error"),
          pending: count("pending"),
          risky: count("no asserts"),
          asserts: report.cases.reduce((sum, c) => sum + c.assertions, 0),
          ...(totals.asserts !== undefined && totals.asserts_total !== undefined ? { asserts_passing: totals.asserts } : {}),
        };
        result.failures = report.cases
          .filter((c) => c.status === "fail" || c.status === "error")
          .map((c) => {
            const message = (c.failure ?? "").replace(/\s*\n\s*/g, " ");
            const line = lineOf(message);
            return { ...where(c), message, ...(line !== undefined ? { line } : {}) };
          });
        result.pending = report.cases.filter((c) => c.status === "pending").map((c) => ({ ...where(c), message: c.skipped ?? "" }));
        result.risky = report.cases.filter((c) => c.status === "no asserts").map(where);
        const failing = (result.summary as { failing: number }).failing;
        result.success = outcome.exitCode === 0 && !outcome.timedOut && failing === 0;
      } else {
        result.summary = null;
        result.failures = [];
        result.pending = [];
        result.risky = [];
        result.success = false;
        result.report_missing = "GUT wrote no JUnit report; see output and errors.";
      }
      result.junit_path = args.junit_path !== undefined ? toResPath(project, junitFile) : null;
      if (imported) result.imported_first = true;
      if (changed.length > 0) result.files_changed = changed.slice(0, 200);
      result.editor = editor;
      return result;
    } finally {
      folder.cleanup();
    }
  },
});

export const HEADLESS_TOOLS = [getGodotExecutable, runHeadlessScene, runHeadlessScript, runGutTests];
