import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, describe, expect, it } from "vitest";
import { install, InstallError, editorsOnProject } from "../../src/cli/install.js";
import { runDoctor } from "../../src/cli/doctor.js";
import { PLUGIN_CFG_RES } from "../../src/cli/project-file.js";
import { assertNoEditorsLeft, createTestProject, godotEnv, removeTestProject, startEditor, type GodotEditor } from "../helpers/godot.js";

// install and doctor against real editors: a healthy project with an open
// editor, and install refusing to edit project.godot under an open editor.

const projects: string[] = [];
const editors: GodotEditor[] = [];

afterAll(async () => {
  for (const editor of editors) await editor.stop();
  for (const dir of projects) removeTestProject(dir);
  assertNoEditorsLeft();
});

/** The fixture project without the addon and with the plugin off. */
function withoutAddon(dir: string): void {
  fs.rmSync(path.join(dir, "addons", "godot_mcp_max"), { recursive: true, force: true });
  const file = path.join(dir, "project.godot");
  fs.writeFileSync(file, fs.readFileSync(file, "utf8").replace(`enabled=PackedStringArray("${PLUGIN_CFG_RES}")`, "enabled=PackedStringArray()"));
}

describe("doctor", () => {
  it("reports a healthy installed project with an open editor as ok", async () => {
    const dir = await createTestProject({ mutate: withoutAddon });
    projects.push(dir);
    const installed = install({ project: dir, force: false, enable: true });
    expect(installed.addon).toBe("copied");
    expect(installed.project_changes).toHaveLength(2);
    const editor = await startEditor({ projectDir: dir });
    editors.push(editor);
    const { checks, exitCode } = await runDoctor({ project: dir }, { env: godotEnv(), cwd: dir });
    const byName = Object.fromEntries(checks.map((c) => [c.name, c]));
    expect(exitCode, JSON.stringify(checks, null, 2)).toBe(0);
    for (const name of ["node", "server", "project", "godot", "addon", "plugin", "bridge", "editor"]) {
      expect(byName[name]?.status, `${name}: ${byName[name]?.message}`).toBe("ok");
    }
    expect(byName.editor!.message).toContain(`pid ${editor.pid}`);
    // The test home has no export templates; GUT is not in the fixture.
    expect(byName.templates!.status).toBe("warn");
    expect(byName.gut!.status).toBe("warn");
    // The editor ran the plugin from the installed copy and kept the bridge line.
    expect(fs.readFileSync(path.join(dir, "project.godot"), "utf8")).toContain("GodotMcpMaxBridge=");
    await editor.stop();
  });
});

describe("install", () => {
  it("refuses to edit project.godot while an editor has the project open", async () => {
    const dir = await createTestProject({ mutate: withoutAddon });
    projects.push(dir);
    const before = fs.readFileSync(path.join(dir, "project.godot"), "utf8");
    // No plugin yet, so no endpoint file: the editor is found by its command line.
    const editor = await startEditor({ projectDir: dir, waitForEndpoint: false });
    editors.push(editor);
    const deadline = Date.now() + 10_000;
    while (!editorsOnProject(dir).includes(editor.pid) && Date.now() < deadline) await sleep(100);
    expect(editorsOnProject(dir)).toContain(editor.pid);
    expect(() => install({ project: dir, force: false, enable: true })).toThrow(InstallError);
    expect(() => install({ project: dir, force: false, enable: true })).toThrow(new RegExp(`pid ${editor.pid}`));
    expect(fs.existsSync(path.join(dir, "addons", "godot_mcp_max"))).toBe(false);
    expect(fs.readFileSync(path.join(dir, "project.godot"), "utf8")).toBe(before);
    // --no-enable copies the addon without touching project.godot, even with the editor open.
    const copied = install({ project: dir, force: false, enable: false });
    expect(copied.addon).toBe("copied");
    expect(fs.readFileSync(path.join(dir, "project.godot"), "utf8")).toBe(before);
    await editor.stop();
  });
});
