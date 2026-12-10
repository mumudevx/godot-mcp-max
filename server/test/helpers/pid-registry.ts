import fs from "node:fs";
import os from "node:os";
import path from "node:path";

/**
 * Records the pid of every Godot process the helpers start, and whether it
 * was seen to exit, in a file shared by all test workers of one run. The
 * global teardown reads it to make sure no editor outlives the suite.
 */
export function registryFile(): string {
  const file = process.env.GODOT_MCP_MAX_PID_REGISTRY;
  if (file) return file;
  // Without the global setup (a single file run by hand), use a per-process file.
  return path.join(os.tmpdir(), `godot-mcp-max-pids-${process.pid}.log`);
}

export function recordStart(pid: number, projectDir: string): void {
  fs.appendFileSync(registryFile(), `start ${pid} ${projectDir}\n`);
}

export function recordExit(pid: number): void {
  fs.appendFileSync(registryFile(), `exit ${pid}\n`);
}

export interface RegistryEntry {
  pid: number;
  projectDir: string;
  exited: boolean;
}

export function readRegistry(file: string = registryFile()): RegistryEntry[] {
  if (!fs.existsSync(file)) return [];
  const entries = new Map<number, RegistryEntry>();
  for (const line of fs.readFileSync(file, "utf8").split("\n")) {
    const [kind, pidText, ...rest] = line.split(" ");
    const pid = Number(pidText);
    if (!Number.isInteger(pid)) continue;
    if (kind === "start") entries.set(pid, { pid, projectDir: rest.join(" "), exited: false });
    if (kind === "exit") {
      const entry = entries.get(pid);
      if (entry) entry.exited = true;
    }
  }
  return [...entries.values()];
}

export function isAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === "EPERM";
  }
}
