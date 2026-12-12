import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { unusableGodotReason } from "./godot-version.js";
import { leakMessage, sweep } from "./pid-registry.js";
import { HOME_PREFIX, TEMP_PREFIX } from "./paths.js";

function tempProjects(): Set<string> {
  return new Set(
    fs
      .readdirSync(os.tmpdir())
      .filter((name) => name.startsWith(TEMP_PREFIX))
      .map((name) => path.join(os.tmpdir(), name)),
  );
}

/**
 * Gives every Godot process of the run an isolated home folder and a shared
 * pid registry. The teardown ends, by pid, every Godot process of the run
 * that is still alive (the ones the helpers started and any process started
 * inside one of the run's temp projects, such as an editor that restarted
 * itself) and fails the run naming the test files that leaked them.
 */
export default function setup(): () => Promise<void> {
  const projectsBefore = tempProjects();
  const file = path.join(os.tmpdir(), `godot-mcp-max-pids-${process.pid}-${Date.now()}.log`);
  fs.writeFileSync(file, "");
  process.env.GODOT_MCP_MAX_PID_REGISTRY = file;
  // One home folder for every Godot process of this run (see godotEnv).
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), HOME_PREFIX)));
  process.env.GODOT_MCP_MAX_TEST_HOME = home;
  const unusable = unusableGodotReason();
  if (unusable) {
    fs.rmSync(file, { force: true });
    fs.rmSync(home, { recursive: true, force: true });
    throw new Error(unusable);
  }

  return async () => {
    const result = await sweep(file);
    fs.rmSync(file, { force: true });
    fs.rmSync(home, { recursive: true, force: true });
    const leftoverProjects = [...tempProjects()].filter((dir) => !projectsBefore.has(dir));
    for (const dir of leftoverProjects) fs.rmSync(dir, { recursive: true, force: true });
    const problems: string[] = [];
    if (result.leaked.length > 0) problems.push(leakMessage(result));
    if (leftoverProjects.length > 0) problems.push(`Test project folders were left behind (now removed): ${leftoverProjects.join(", ")}`);
    if (problems.length > 0) throw new Error(problems.join("\n"));
  };
}
