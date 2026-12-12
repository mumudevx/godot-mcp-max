import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { CappedText } from "./capped-text.js";
import { EngineOutputParser, stripAnsi, type EngineMessage } from "./engine-output.js";

/**
 * Starts Godot processes for the headless and export tools and makes sure
 * none outlives its call or the server: a run is stopped by pid (with every
 * process it started) on timeout, on cancel and when the server exits.
 * Arguments are an argv list, never a shell line.
 */

/** Time between SIGTERM and SIGKILL. */
const KILL_GRACE_MS = 2_000;

export interface RunSpec {
  executable: string;
  args: string[];
  cwd: string;
  env: NodeJS.ProcessEnv;
  timeoutMs: number;
  signal?: AbortSignal | undefined;
  /**
   * Lines "[godot-mcp-max:<token>] {json}" on stdout are taken out of the
   * output and returned as events. Only the runner script prints them.
   */
  markerToken?: string;
  /**
   * Keep standard input open as a pipe, and close it when the runner prints
   * its finalize event: the runner's watchdog ends the process when the pipe
   * closes before that (the server is gone).
   */
  watchStdin?: boolean;
  headChars?: number;
  tailChars?: number;
}

export interface RunOutcome {
  exitCode: number | null;
  signal: string | null;
  timedOut: boolean;
  cancelled: boolean;
  durationMs: number;
  startedAt: number;
  stdout: string;
  stderr: string;
  truncated: boolean;
  /**
   * Lines of stdout without marker lines, numbered from 0 (the first and
   * last MAX_STDOUT_LINES / 2 when there are more).
   */
  stdoutLines: Array<{ n: number; text: string }>;
  /** Number of stdout lines in all. */
  stdoutLineCount: number;
  /** Marker events in order; _line is the number of stdout lines before it. */
  events: Array<Record<string, unknown> & { _line: number }>;
  messages: EngineMessage[];
  /** Messages left out after the first 200. */
  messagesDropped: number;
  pid: number | undefined;
}

interface LiveRun {
  child: ChildProcess;
  pid: number;
}

/** Runs that have not exited yet, for stopAllRuns(). */
const live = new Set<LiveRun>();
let exitHookInstalled = false;

function installExitHook(): void {
  if (exitHookInstalled) return;
  exitHookInstalled = true;
  process.once("exit", () => stopAllRuns());
}

/** Pids of every process below pid (children, their children, ...). POSIX only. */
export function descendantsOf(pid: number): number[] {
  if (process.platform === "win32") return [];
  let listing = "";
  try {
    listing = execFileSync("ps", ["-A", "-o", "pid=,ppid="], { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 });
  } catch {
    return [];
  }
  const children = new Map<number, number[]>();
  for (const line of listing.split("\n")) {
    const m = /^\s*(\d+)\s+(\d+)\s*$/.exec(line);
    if (!m) continue;
    const child = Number(m[1]);
    const parent = Number(m[2]);
    children.set(parent, [...(children.get(parent) ?? []), child]);
  }
  const out: number[] = [];
  const queue = [pid];
  while (queue.length > 0) {
    const current = queue.shift() as number;
    for (const child of children.get(current) ?? []) {
      if (!out.includes(child)) {
        out.push(child);
        queue.push(child);
      }
    }
  }
  return out;
}

function alive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === "EPERM";
  }
}

function signalPids(pids: number[], signal: NodeJS.Signals): void {
  for (const pid of pids) {
    try {
      process.kill(pid, signal);
    } catch {
      // Already gone.
    }
  }
}

/** Stops one process and everything it started, by pid: SIGTERM, then SIGKILL. */
async function stopTree(run: LiveRun, exited: Promise<unknown>): Promise<void> {
  if (process.platform === "win32") {
    try {
      execFileSync("taskkill", ["/PID", String(run.pid), "/T", "/F"], { stdio: "ignore" });
    } catch {
      // Already gone.
    }
    await exited;
    return;
  }
  const pids = [run.pid, ...descendantsOf(run.pid)];
  signalPids(pids, "SIGTERM");
  const done = await Promise.race([
    exited.then(() => true),
    new Promise<boolean>((resolve) => setTimeout(() => resolve(false), KILL_GRACE_MS)),
  ]);
  const left = pids.filter(alive);
  if (!done || left.length > 0) signalPids(left, "SIGKILL");
  await exited;
}

/**
 * Ends every run of this server at once (SIGKILL by pid, with the
 * processes each run started). Called when the server exits.
 */
export function stopAllRuns(): void {
  for (const run of [...live]) {
    if (process.platform === "win32") {
      try {
        execFileSync("taskkill", ["/PID", String(run.pid), "/T", "/F"], { stdio: "ignore" });
      } catch {
        // Already gone.
      }
      continue;
    }
    signalPids([run.pid, ...descendantsOf(run.pid)], "SIGKILL");
  }
  live.clear();
}

/** Number of runs still going (for tests). */
export function liveRunCount(): number {
  return live.size;
}

/** Splits a stream into lines; the last partial line waits for more data. */
class LineSplitter {
  private rest = "";
  constructor(private readonly onLine: (line: string) => void) {}
  push(text: string): void {
    const parts = (this.rest + text).split("\n");
    this.rest = parts.pop() ?? "";
    for (const part of parts) this.onLine(part);
  }
  end(): void {
    if (this.rest.length > 0) this.onLine(this.rest);
    this.rest = "";
  }
}

const MAX_STDOUT_LINES = 400;

/** Starts Godot and waits for it to exit, to time out, or to be cancelled. */
export async function runGodotProcess(spec: RunSpec): Promise<RunOutcome> {
  installExitHook();
  const startedAt = Date.now();
  const child = spawn(spec.executable, spec.args, {
    cwd: spec.cwd,
    env: spec.env,
    stdio: [spec.watchStdin ? "pipe" : "ignore", "pipe", "pipe"],
    windowsHide: true,
  });
  const exited = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>((resolve) => {
    child.once("close", (code, signal) => resolve({ code, signal }));
  });
  const spawnError = new Promise<Error>((resolve) => child.once("error", resolve));
  const pid = child.pid;
  if (pid === undefined) {
    const error = await spawnError;
    throw error;
  }
  const run: LiveRun = { child, pid };
  live.add(run);
  child.stdin?.on("error", () => {});

  const stdout = new CappedText(spec.headChars, spec.tailChars);
  const stderr = new CappedText(spec.headChars, spec.tailChars);
  const stdoutParser = new EngineOutputParser();
  const stderrParser = new EngineOutputParser();
  const events: RunOutcome["events"] = [];
  const headLines: Array<{ n: number; text: string }> = [];
  const tailLines: Array<{ n: number; text: string }> = [];
  let lineCount = 0;
  const marker = spec.markerToken ? `[godot-mcp-max:${spec.markerToken}] ` : null;

  const outLines = new LineSplitter((raw) => {
    const line = stripAnsi(raw).replace(/\r$/, "");
    if (marker && line.startsWith(marker)) {
      try {
        const event = JSON.parse(line.slice(marker.length)) as Record<string, unknown>;
        events.push({ ...event, _line: lineCount });
        if (event.event === "finalize") child.stdin?.end();
      } catch {
        // A cut line; ignore it.
      }
      return;
    }
    stdout.append(`${line}\n`);
    stdoutParser.push(line);
    const entry = { n: lineCount, text: line };
    lineCount++;
    if (headLines.length < MAX_STDOUT_LINES / 2) headLines.push(entry);
    else {
      tailLines.push(entry);
      if (tailLines.length > MAX_STDOUT_LINES / 2) tailLines.shift();
    }
  });
  const errLines = new LineSplitter((raw) => {
    const line = stripAnsi(raw).replace(/\r$/, "");
    stderr.append(`${line}\n`);
    stderrParser.push(line);
  });
  child.stdout?.setEncoding("utf8");
  child.stderr?.setEncoding("utf8");
  child.stdout?.on("data", (d: string) => outLines.push(d));
  child.stderr?.on("data", (d: string) => errLines.push(d));

  let timedOut = false;
  let cancelled = false;
  let stopping: Promise<void> | null = null;
  const stop = (): Promise<void> => {
    stopping ??= stopTree(run, exited);
    return stopping;
  };
  const timer = setTimeout(() => {
    timedOut = true;
    void stop();
  }, spec.timeoutMs);
  const onAbort = (): void => {
    cancelled = true;
    void stop();
  };
  if (spec.signal) {
    if (spec.signal.aborted) onAbort();
    else spec.signal.addEventListener("abort", onAbort, { once: true });
  }

  const result = await exited;
  clearTimeout(timer);
  spec.signal?.removeEventListener("abort", onAbort);
  if (stopping) await stopping;
  live.delete(run);
  outLines.end();
  errLines.end();
  const messages = [...stderrParser.finish(), ...stdoutParser.finish()];
  const stdoutLines = [...headLines, ...tailLines];
  return {
    exitCode: result.code,
    signal: result.signal,
    timedOut,
    cancelled,
    durationMs: Date.now() - startedAt,
    startedAt,
    stdout: stdout.toString(),
    stderr: stderr.toString(),
    truncated: stdout.truncated || stderr.truncated,
    stdoutLines,
    stdoutLineCount: lineCount,
    events,
    messages,
    messagesDropped: stderrParser.dropped + stdoutParser.dropped,
    pid,
  };
}
