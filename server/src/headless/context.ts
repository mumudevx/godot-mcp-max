import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { currentEndpoint } from "../bridge/editor-follow.js";
import { GodotError } from "../bridge/errors.js";
import type { ServerConfig } from "../config.js";
import type { ToolContext } from "../tools/manifest.js";
import type { EngineMessage } from "./engine-output.js";
import { findGodot, notFoundError, realDeps, type GodotExecutable, type SearchResult } from "./executable.js";
import { maskArgs, maskText } from "./mask.js";
import type { RunOutcome } from "./process.js";

/**
 * What the headless and export tools share: the project folder, the Godot
 * executable (searched once per server, again on refresh), temp folders
 * outside the project, the common result fields, and the editor rescan
 * after a run that wrote into the project.
 */

const searches = new WeakMap<ServerConfig, SearchResult>();

/** The project folder of the server (--project, GODOT_PROJECT or the working directory). */
export function projectDir(ctx: ToolContext): string {
  return ctx.editor.projectDir();
}

/** The connected editor's executable, and the endpoint file's, when there are any. */
function editorExecutables(ctx: ToolContext): { editor?: string; endpoint?: string } {
  const out: { editor?: string; endpoint?: string } = {};
  const fromHello = ctx.editor.hello?.executable;
  if (fromHello) out.editor = fromHello;
  try {
    const endpoint = currentEndpoint(projectDir(ctx));
    if (endpoint?.executable) out.endpoint = endpoint.executable;
  } catch {
    // No project: nothing to read.
  }
  return out;
}

/** Searches for Godot (cached per server unless refresh). */
export async function searchGodot(ctx: ToolContext, refresh = false): Promise<SearchResult> {
  const cached = searches.get(ctx.config);
  if (cached && !refresh) return cached;
  const fromEditor = editorExecutables(ctx);
  const result = await findGodot(
    { godotArg: ctx.config.godotArg, editorExecutable: fromEditor.editor, endpointExecutable: fromEditor.endpoint },
    realDeps(ctx.config.env),
  );
  if (result.found) searches.set(ctx.config, result);
  return result;
}

/** The Godot executable, or godot_not_found naming where it looked and how to set it. */
export async function requireGodot(ctx: ToolContext): Promise<GodotExecutable> {
  const result = await searchGodot(ctx);
  if (!result.found) throw notFoundError(result);
  return result.found;
}

const RUN_FOLDER_PREFIX = "godot-mcp-max-run-";
/** Run folders of this server that are not removed yet: removed on exit too. */
const openRunFolders = new Set<string>();
let runFolderHookInstalled = false;
/** A run folder this old is left from a server that was killed. */
const STALE_RUN_FOLDER_MS = 24 * 60 * 60 * 1000;

function removeRunFolder(dir: string): void {
  openRunFolders.delete(dir);
  try {
    fs.rmSync(dir, { recursive: true, force: true });
  } catch {
    // Already gone, or not ours to remove.
  }
}

/**
 * Removes run folders a killed server could not remove: only empty ones
 * (the runner deletes its files as soon as it read them) older than a day,
 * so a run of another server is never touched.
 */
function sweepStaleRunFolders(): void {
  let names: string[];
  try {
    names = fs.readdirSync(os.tmpdir()).filter((n) => n.startsWith(RUN_FOLDER_PREFIX));
  } catch {
    return;
  }
  const now = Date.now();
  for (const name of names) {
    const dir = path.join(os.tmpdir(), name);
    try {
      if (now - fs.statSync(dir).mtimeMs > STALE_RUN_FOLDER_MS && fs.readdirSync(dir).length === 0) fs.rmdirSync(dir);
    } catch {
      // Gone meanwhile, or not ours.
    }
  }
}

/** A new empty folder outside the project for one run; removed by cleanup() or when the server exits. */
export function runFolder(): { dir: string; cleanup: () => void } {
  if (!runFolderHookInstalled) {
    runFolderHookInstalled = true;
    sweepStaleRunFolders();
    process.once("exit", () => {
      for (const dir of [...openRunFolders]) removeRunFolder(dir);
    });
  }
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), RUN_FOLDER_PREFIX)));
  openRunFolders.add(dir);
  return { dir, cleanup: () => removeRunFolder(dir) };
}

export function newToken(): string {
  return crypto.randomBytes(16).toString("hex");
}

/** Environment of a run: the server's own, plus the caller's extra variables. */
export function runEnv(ctx: ToolContext, extra: Record<string, string> = {}): NodeJS.ProcessEnv {
  return { ...ctx.config.env, ...extra };
}

export function messageJson(m: EngineMessage): Record<string, unknown> {
  const out: Record<string, unknown> = { severity: m.severity, message: m.message };
  if (m.file !== undefined) out.file = m.file;
  if (m.line !== undefined) out.line = m.line;
  if (m.function !== undefined) out.function = m.function;
  if (m.source !== undefined) out.source = m.source;
  return out;
}

/**
 * The fields every run result has. secrets are values (env values) to mask
 * wherever they appear in the output.
 */
export function baseResult(
  outcome: RunOutcome,
  exe: GodotExecutable,
  args: string[],
  messages: Array<Record<string, unknown>> = outcome.messages.map(messageJson),
  secrets: string[] = [],
): Record<string, unknown> {
  const out: Record<string, unknown> = {
    exit_code: outcome.exitCode,
    timed_out: outcome.timedOut,
    duration_ms: outcome.durationMs,
    command: maskArgs([exe.path, ...args]),
    output: {
      stdout: maskText(outcome.stdout, secrets),
      stderr: maskText(outcome.stderr, secrets),
      truncated: outcome.truncated,
    },
    errors: messages.map((m) => ({ ...m, message: maskText(String(m.message), secrets) })),
    warnings: messages.filter((m) => m.severity === "warning").length,
    godot: { path: exe.path, version: exe.version },
  };
  if (outcome.signal) out.signal = outcome.signal;
  if (outcome.messagesDropped > 0) out.errors_dropped = outcome.messagesDropped;
  return out;
}

/** Thrown when the client cancelled the call while Godot ran (the run was stopped). */
export function cancelledError(): GodotError {
  return new GodotError("cancelled", "The call was cancelled; the Godot process was stopped.");
}

/** Path and mtime of every file under dir (no hidden folders, no .godot), at most limit files. */
export function snapshot(dir: string, limit = 20_000): Map<string, number> {
  const out = new Map<string, number>();
  const walk = (current: string): void => {
    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(current, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (out.size >= limit) return;
      if (entry.name.startsWith(".")) continue;
      const full = path.join(current, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.isFile()) {
        try {
          out.set(full, fs.statSync(full).mtimeMs);
        } catch {
          // Gone meanwhile.
        }
      }
    }
  };
  walk(dir);
  return out;
}

/** res:// paths of files added or changed between two snapshots. */
export function changedFiles(project: string, before: Map<string, number>, after: Map<string, number>): string[] {
  const out: string[] = [];
  for (const [file, mtime] of after) {
    if (before.get(file) !== mtime) out.push(`res://${path.relative(project, file).split(path.sep).join("/")}`);
  }
  return out.sort();
}

/** Whether an editor is open on the project (its endpoint file is there). */
export function editorMayBeOpen(ctx: ToolContext): boolean {
  try {
    return ctx.editor.connected || currentEndpoint(projectDir(ctx)) !== null;
  } catch {
    return false;
  }
}

/**
 * After a run that wrote into the project: with an editor connected (or
 * reachable through its endpoint file), asks it to scan the project for
 * changed files (EditorFileSystem.scan). Never starts an editor.
 */
export async function rescanEditor(ctx: ToolContext, wrote: boolean): Promise<Record<string, unknown>> {
  if (!editorMayBeOpen(ctx)) return { connected: false, rescanned: false };
  try {
    if (!ctx.editor.connected) await ctx.editor.connect({ timeoutMs: 3_000 });
  } catch (error) {
    // A stale endpoint file (the editor is gone) is not worth an error.
    if (error instanceof GodotError && ["connection_refused", "endpoint_missing", "endpoint_invalid"].includes(error.code)) {
      return { connected: false, rescanned: false };
    }
    return { connected: false, rescanned: false, error: error instanceof Error ? error.message : String(error) };
  }
  if (!wrote) return { connected: true, rescanned: false };
  try {
    await ctx.editor.call("wait_for_import", { rescan: true, timeout_ms: 0 }, { timeoutMs: 15_000 });
    return { connected: true, rescanned: true };
  } catch (error) {
    return { connected: true, rescanned: false, error: error instanceof Error ? error.message : String(error) };
  }
}

/**
 * A res:// or absolute path to an absolute path. res:// must stay inside
 * the project (no ".." out of it).
 */
export function toAbsolute(project: string, input: string, what: string): string {
  if (input.startsWith("res://")) {
    const rel = input.slice("res://".length);
    const full = path.resolve(project, rel);
    if (full !== project && !full.startsWith(project + path.sep)) {
      throw new GodotError("invalid_params", `${what} ${input} leaves the project.`, "Use a res:// path inside the project, or an absolute path.");
    }
    return full;
  }
  if (/^[a-z][a-z0-9+.-]*:\/\//i.test(input) && !/^[a-zA-Z]:[\\/]/.test(input)) {
    throw new GodotError("invalid_params", `${what} ${input} is not a file path.`, "Use a res:// path or an absolute path.");
  }
  return path.resolve(project, input);
}

/** An absolute path inside the project as res://, else unchanged. */
export function toResPath(project: string, file: string): string {
  const rel = path.relative(project, file);
  if (rel === "" || rel.startsWith("..") || path.isAbsolute(rel)) return file;
  return `res://${rel.split(path.sep).join("/")}`;
}

/** A res:// path given by the caller: must start with res:// or uid:// and stay in the project. */
export function checkResPath(input: string, what: string): string {
  if (!/^(res|uid):\/\//.test(input)) {
    throw new GodotError("invalid_params", `${what} must be a res:// or uid:// path, got ${JSON.stringify(input)}.`);
  }
  if (input.startsWith("res://") && input.split("/").includes("..")) {
    throw new GodotError("invalid_params", `${what} ${input} leaves the project.`);
  }
  return input;
}
