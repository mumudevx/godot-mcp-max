import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { isAlive, readRegistry } from "./pid-registry.js";
import { HOME_PREFIX, TEMP_PREFIX } from "./paths.js";

/** Command line of a process, or "" if it cannot be read. */
function commandLine(pid: number): string {
  try {
    return execFileSync("ps", ["-o", "command=", "-p", String(pid)], { encoding: "utf8" }).trim();
  } catch {
    return "";
  }
}

function tempProjects(): Set<string> {
  return new Set(
    fs
      .readdirSync(os.tmpdir())
      .filter((name) => name.startsWith(TEMP_PREFIX))
      .map((name) => path.join(os.tmpdir(), name)),
  );
}

export default function setup(): () => void {
  const projectsBefore = tempProjects();
  const file = path.join(os.tmpdir(), `godot-mcp-max-pids-${process.pid}-${Date.now()}.log`);
  fs.writeFileSync(file, "");
  process.env.GODOT_MCP_MAX_PID_REGISTRY = file;
  // One home folder for every Godot process of this run (see godotEnv).
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), HOME_PREFIX)));
  process.env.GODOT_MCP_MAX_TEST_HOME = home;

  return () => {
    const leaked = readRegistry(file).filter((e) => !e.exited && isAlive(e.pid));
    for (const entry of leaked) {
      // Only end a process that is provably one of ours: same pid and its
      // command line names our temp project. Never match by name.
      const cmd = commandLine(entry.pid);
      if (cmd.includes(TEMP_PREFIX) && cmd.includes(entry.projectDir)) {
        try {
          process.kill(entry.pid, "SIGKILL");
        } catch {
          // Already gone.
        }
      }
    }
    fs.rmSync(file, { force: true });
    fs.rmSync(home, { recursive: true, force: true });
    const leftoverProjects = [...tempProjects()].filter((dir) => !projectsBefore.has(dir));
    for (const dir of leftoverProjects) fs.rmSync(dir, { recursive: true, force: true });
    if (leftoverProjects.length > 0) {
      throw new Error(`Test project folders were left behind (now removed): ${leftoverProjects.join(", ")}`);
    }
    if (leaked.length > 0) {
      throw new Error(
        `Godot processes started by the tests were still running after the suite: ${leaked
          .map((e) => `${e.pid} (${e.projectDir})`)
          .join(", ")}. They have been ended.`,
      );
    }
  };
}
