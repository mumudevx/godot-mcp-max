// The global teardown's leak check, proved with editors leaked on purpose.
// The leaks are recorded in a registry file of this test only (not the
// run's), so the suite's own teardown does not see them; the test runs the
// same sweep the teardown runs and checks that it ends every leaked process
// by pid and names this test file.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, describe, expect, it } from "vitest";
import { assertNoEditorsLeft, removeTestProject, startEditor } from "../helpers/godot.js";
import { isAlive, leakMessage, readRegistryFull, registryFile, sweep } from "../helpers/pid-registry.js";
import { ToolSession } from "../helpers/project-tools.js";

const THIS_FILE = "test/integration/leak-teardown.test.ts";

/** Waits until the endpoint file of a project names a process other than oldPid. */
async function restartedPid(projectDir: string, oldPid: number, timeoutMs = 60_000): Promise<number> {
  const file = path.join(projectDir, ".godot", "mcp_max", "endpoint.json");
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const pid = (JSON.parse(fs.readFileSync(file, "utf8")) as { pid: number }).pid;
      if (pid !== oldPid) return pid;
    } catch {
      // Between editors there is no endpoint file.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`No restarted editor in ${projectDir} after ${timeoutMs} ms.`);
}

const projects: string[] = [];

afterAll(() => {
  for (const dir of projects) if (fs.existsSync(dir)) removeTestProject(dir);
});

describe("leaked Godot processes", () => {
  it("the teardown sweep ends a forgotten editor and an unfollowed restarted editor by pid and names the test file", async () => {
    const runRegistry = process.env.GODOT_MCP_MAX_PID_REGISTRY;
    const ownRegistry = path.join(fs.realpathSync(os.tmpdir()), `godot-mcp-max-pids-leak-test-${process.pid}-${Date.now()}.log`);
    fs.writeFileSync(ownRegistry, "");
    process.env.GODOT_MCP_MAX_PID_REGISTRY = ownRegistry;
    let forgottenPid = 0;
    let restartedEditorPid = 0;
    try {
      expect(registryFile()).toBe(ownRegistry);
      // 1. An editor whose test never stops it (a failed beforeAll, a test
      // that times out before its afterAll runs).
      const forgotten = await startEditor();
      projects.push(forgotten.projectDir);
      forgottenPid = forgotten.pid;

      // 2. An editor that restarts itself (reload_project with restart) and
      // is not followed: the new process is no child of the test and was
      // never registered.
      const session = await ToolSession.start();
      projects.push(session.projectDir);
      const answer = await session.ok<{ restarting: boolean; old_pid: number }>("reload_project", { restart: true });
      expect(answer.restarting).toBe(true);
      restartedEditorPid = await restartedPid(session.projectDir, answer.old_pid);
      session.client.close();
      expect(isAlive(restartedEditorPid)).toBe(true);
      const registered = readRegistryFull(ownRegistry);
      expect(registered.processes.map((p) => p.pid)).not.toContain(restartedEditorPid);
      expect(registered.processes.find((p) => p.pid === forgottenPid)?.testFile).toBe(THIS_FILE);

      // The teardown's sweep.
      const result = await sweep(ownRegistry);
      expect(result.survivors).toEqual([]);
      expect(result.leaked).toEqual(
        expect.arrayContaining([
          { pid: forgottenPid, projectDir: forgotten.projectDir, testFile: THIS_FILE, how: "registered" },
          { pid: restartedEditorPid, projectDir: session.projectDir, testFile: THIS_FILE, how: "unregistered" },
        ]),
      );
      expect(isAlive(forgottenPid)).toBe(false);
      expect(isAlive(restartedEditorPid)).toBe(false);
      const message = leakMessage(result);
      expect(message).toContain(`${THIS_FILE}: `);
      expect(message).toContain(`pid ${forgottenPid}`);
      expect(message).toContain(`pid ${restartedEditorPid}`);
      // Nothing is left for a second sweep.
      expect((await sweep(ownRegistry)).leaked).toEqual([]);
      await forgotten.exited;
    } finally {
      for (const pid of [forgottenPid, restartedEditorPid]) {
        if (pid && isAlive(pid)) process.kill(pid, "SIGKILL");
      }
      process.env.GODOT_MCP_MAX_PID_REGISTRY = runRegistry;
      fs.rmSync(ownRegistry, { force: true });
    }
    assertNoEditorsLeft();
  });

  it("stopping an editor ends a restarted editor nobody followed, and the file fails naming it", async () => {
    const session = await ToolSession.start();
    projects.push(session.projectDir);
    const answer = await session.ok<{ restarting: boolean; old_pid: number }>("reload_project", { restart: true });
    const newPid = await restartedPid(session.projectDir, answer.old_pid);
    session.client.close();
    await session.editor.stop({ keepProject: true });
    expect(isAlive(newPid)).toBe(false);
    expect(() => assertNoEditorsLeft()).toThrow(new RegExp(`nobody followed.*${newPid}`));
    // Reported once.
    assertNoEditorsLeft();
  });
});
