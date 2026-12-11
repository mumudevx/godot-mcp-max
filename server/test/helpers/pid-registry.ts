import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { expect } from "vitest";
import { TEMP_PREFIX } from "./paths.js";

/**
 * Records the pid of every Godot process the helpers start, the test file
 * that started it, whether it was seen to exit, and every temp project the
 * helpers create, in a file shared by all test workers of one run. The
 * global teardown reads it (sweep()) to make sure no Godot process outlives
 * the suite: neither one the helpers started nor one started by such a
 * process on its own (an editor that restarted itself, a game the editor
 * ran, a documentation dump).
 */
export function registryFile(): string {
  const file = process.env.GODOT_MCP_MAX_PID_REGISTRY;
  if (file) return file;
  // Without the global setup (a single file run by hand), use a per-process file.
  return path.join(os.tmpdir(), `godot-mcp-max-pids-${process.pid}.log`);
}

/**
 * The test file running in this worker (relative to the server folder), or
 * "" outside a test. Read from vitest's expect state, which the runner sets
 * per file.
 */
export function currentTestFile(): string {
  let file = "";
  try {
    file = expect.getState().testPath ?? "";
  } catch {
    file = "";
  }
  if (!file) return "";
  const relative = path.relative(process.cwd(), file);
  return relative.startsWith("..") ? file : relative;
}

// Lines are tab-separated: kind, pid or path, then the fields of the kind.
function append(fields: Array<string | number>): void {
  fs.appendFileSync(registryFile(), `${fields.join("\t")}\n`);
}

export function recordStart(pid: number, projectDir: string): void {
  append(["start", pid, projectDir, currentTestFile()]);
}

export function recordExit(pid: number): void {
  append(["exit", pid]);
}

/** Records a temp project folder the helpers created, so the sweep can find processes started inside it. */
export function recordProject(projectDir: string): void {
  append(["project", projectDir, currentTestFile()]);
}

export interface RegistryEntry {
  pid: number;
  projectDir: string;
  /** The test file that started the process ("" when unknown). */
  testFile: string;
  exited: boolean;
}

export interface Registry {
  processes: RegistryEntry[];
  /** Every temp project folder of the run and the test file that made or used it first. */
  projects: Map<string, string>;
}

export function readRegistryFull(file: string = registryFile()): Registry {
  const processes = new Map<number, RegistryEntry>();
  const projects = new Map<string, string>();
  if (!fs.existsSync(file)) return { processes: [], projects };
  for (const line of fs.readFileSync(file, "utf8").split("\n")) {
    const [kind, first, ...rest] = line.split("\t");
    if (kind === "project" && first) {
      if (!projects.has(first)) projects.set(first, rest[0] ?? "");
      continue;
    }
    const pid = Number(first);
    if (!Number.isInteger(pid)) continue;
    if (kind === "start") {
      const projectDir = rest[0] ?? "";
      const testFile = rest[1] ?? "";
      processes.set(pid, { pid, projectDir, testFile, exited: false });
      if (projectDir && !projects.has(projectDir)) projects.set(projectDir, testFile);
    }
    if (kind === "exit") {
      const entry = processes.get(pid);
      if (entry) entry.exited = true;
    }
  }
  return { processes: [...processes.values()], projects };
}

export function readRegistry(file: string = registryFile()): RegistryEntry[] {
  return readRegistryFull(file).processes;
}

export function isAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === "EPERM";
  }
}

/** pid and command line of every process on the machine. */
function processList(): Array<{ pid: number; command: string }> {
  let listing = "";
  try {
    listing = execFileSync("ps", ["-axo", "pid=,command="], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  } catch {
    return [];
  }
  const out: Array<{ pid: number; command: string }> = [];
  for (const line of listing.split("\n")) {
    const match = /^\s*(\d+)\s+(.*)$/.exec(line);
    if (match) out.push({ pid: Number(match[1]), command: match[2] as string });
  }
  return out;
}

/**
 * Pids of processes whose command line names the temp project folder dir
 * (one of ours: its name starts with TEMP_PREFIX and it was made by
 * mkdtemp for this run). Godot processes started inside a test project
 * carry its path: editors (also one that restarted itself), games and
 * documentation dumps the editor started. Never matched by process name.
 */
export function processesInProject(dir: string, list: Array<{ pid: number; command: string }> = processList()): number[] {
  if (!path.basename(dir).startsWith(TEMP_PREFIX)) return [];
  return list
    .filter((p) => p.pid !== process.pid && isGodotCommand(p.command))
    .filter((p) => p.command.includes(`${dir} `) || p.command.endsWith(dir) || p.command.includes(`${dir}/`))
    .map((p) => p.pid);
}

/**
 * Whether a command line runs a Godot executable: the part before the first
 * option (" -", so the program may contain spaces) has "godot" in its
 * file name. The MCP server (node .../index.js --project <dir>) and other
 * tools that name the project are not Godot processes.
 */
export function isGodotCommand(command: string): boolean {
  const cut = command.indexOf(" -");
  const program = cut === -1 ? command : command.slice(0, cut);
  return /godot/i.test(program.trim().split(/[\\/]/).pop() ?? "");
}

export interface LeakedProcess {
  pid: number;
  projectDir: string;
  testFile: string;
  /** "registered": started by a helper; "unregistered": found by its project folder. */
  how: "registered" | "unregistered";
}

export interface SweepResult {
  leaked: LeakedProcess[];
  /** The leaked processes that were still alive after SIGKILL (should be none). */
  survivors: number[];
}

/**
 * Ends every Godot process of a run that is still alive: the ones the
 * registry lists as started and not exited (only if the command line still
 * names their project, so a reused pid is never touched) and any other
 * process whose command line names one of the run's temp projects. SIGKILL
 * by pid, then waits up to timeoutMs for them to go.
 */
export async function sweep(file: string, timeoutMs = 5_000): Promise<SweepResult> {
  const registry = readRegistryFull(file);
  const leaked = new Map<number, LeakedProcess>();
  const list = processList();
  const commands = new Map(list.map((p) => [p.pid, p.command]));
  for (const entry of registry.processes) {
    if (entry.exited || !isAlive(entry.pid)) continue;
    const command = commands.get(entry.pid) ?? "";
    if (entry.projectDir && command.includes(entry.projectDir)) {
      leaked.set(entry.pid, { pid: entry.pid, projectDir: entry.projectDir, testFile: entry.testFile, how: "registered" });
    }
  }
  for (const [dir, testFile] of registry.projects) {
    for (const pid of processesInProject(dir, list)) {
      if (!leaked.has(pid)) leaked.set(pid, { pid, projectDir: dir, testFile, how: "unregistered" });
    }
  }
  for (const entry of leaked.values()) {
    try {
      process.kill(entry.pid, "SIGKILL");
    } catch {
      // Already gone.
    }
  }
  const deadline = Date.now() + timeoutMs;
  const pids = [...leaked.keys()];
  while (pids.some(isAlive) && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 50));
  return { leaked: [...leaked.values()], survivors: pids.filter(isAlive) };
}

/** The error message of a sweep that found leaked processes, naming the test files. */
export function leakMessage(result: SweepResult): string {
  const byFile = new Map<string, LeakedProcess[]>();
  for (const entry of result.leaked) {
    const key = entry.testFile || "(unknown test file)";
    byFile.set(key, [...(byFile.get(key) ?? []), entry]);
  }
  const lines = [...byFile.entries()].map(
    ([file, entries]) => `${file}: ${entries.map((e) => `pid ${e.pid} (${e.how}, ${e.projectDir})`).join(", ")}`,
  );
  const survivors = result.survivors.length > 0 ? ` Still alive after SIGKILL: ${result.survivors.join(", ")}.` : "";
  return `Godot processes started by the tests were still running after the suite and have been ended:\n${lines.join("\n")}${survivors}`;
}
