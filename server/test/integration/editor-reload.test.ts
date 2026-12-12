import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { Endpoint } from "../../src/bridge/discovery.js";
import type { ServerConfig } from "../../src/config.js";
import { reloadPlugin, reloadProject } from "../../src/tools/editor.js";
import type { ToolContext } from "../../src/tools/manifest.js";
import { isAlive } from "../helpers/pid-registry.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { SCENE_FIXTURE_ERRORS, startSceneSession } from "../helpers/scene-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";

const LEVEL = "res://scene_fixture/level.tscn";
const PLAIN = "res://scene_fixture/plain.gd";

let session: ToolSession;

beforeAll(async () => {
  session = await startSceneSession();
});

afterAll(async () => {
  await session?.stop(SCENE_FIXTURE_ERRORS);
});

const disk = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));
const endpointOf = (): Endpoint =>
  JSON.parse(fs.readFileSync(path.join(session.projectDir, ".godot", "mcp_max", "endpoint.json"), "utf8")) as Endpoint;

/** A server-side tool context with its own client to the session's editor. */
function toolContext(): { ctx: ToolContext; client: EditorClient } {
  const client = new EditorClient({ locateProject: () => session.projectDir });
  return { ctx: { editor: client, config: {} as ServerConfig }, client };
}

/** Waits until the endpoint file names a process other than oldPid. */
async function newEditorPid(oldPid: number, timeoutMs = 60_000): Promise<number> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const endpoint = endpointOf();
      if (endpoint.pid !== oldPid) return endpoint.pid;
    } catch {
      // Between editors there is no endpoint file.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`No new editor process after ${timeoutMs} ms. Output:\n${session.editor.output}`);
}

describe("reload_project without restart", () => {
  it("reloads a scene and a script tab changed on disk, and keeps the ones with unsaved changes", async () => {
    await session.ok("open_scene", { path: LEVEL });
    await session.ok("open_scene", { path: "res://main.tscn" });
    await session.ok("add_node", { scene: "res://main.tscn", parent: ".", type: "Node", name: "UnsavedEdit" });
    await session.ok("internal.open_script", { path: PLAIN });
    fs.writeFileSync(disk(LEVEL), fs.readFileSync(disk(LEVEL), "utf8").replace('[node name="UI"', '[node name="UIRenamed"'));
    fs.writeFileSync(disk("res://main.tscn"), fs.readFileSync(disk("res://main.tscn"), "utf8") + "\n");
    fs.appendFileSync(disk(PLAIN), "# changed on disk\n");

    const result = await session.ok<{ rescanned: boolean; reloaded: string[]; kept_unsaved: string[]; duration_ms: number }>(
      "reload_project",
    );
    expect(result.rescanned).toBe(true);
    // Script tabs are reloaded from Godot 4.7 (ScriptEditor tab API); before
    // it the result says so in a note and the tab keeps its text.
    const tabs = godotAtLeast("4.7");
    expect(result.reloaded).toEqual(expect.arrayContaining(tabs ? [LEVEL, PLAIN] : [LEVEL]));
    if (!tabs) expect((result as { note?: string }).note).toMatch(/4\.7/);
    expect(result.kept_unsaved).toEqual(["res://main.tscn"]);
    expect(result.duration_ms).toBeGreaterThanOrEqual(0);

    const tree = await session.ok<{ root: { children?: Array<{ name: string }> } }>("get_scene_tree", { scene: LEVEL });
    expect(JSON.stringify(tree)).toContain("UIRenamed");
    if (tabs) {
      const script = await session.ok<{ source: string }>("internal.script_state", { path: PLAIN });
      expect(script.source).toContain("# changed on disk");
    }
    const main = await session.ok<{ unsaved: boolean }>("get_scene_tree", { scene: "res://main.tscn" });
    expect(JSON.stringify(main)).toContain("UnsavedEdit");
  });

  it("with nothing changed reloads nothing", async () => {
    const result = await session.ok<{ reloaded: string[] }>("reload_project");
    expect(result.reloaded).toEqual([]);
  });

  it("refuses save or discard_unsaved without restart", async () => {
    expect((await session.fail("reload_project", { save: true })).code).toBe("invalid_params");
  });
});

describe("reload_project with restart", () => {
  it("refuses while something is unsaved, naming it", async () => {
    const error = await session.fail("reload_project", { restart: true });
    expect(error.code).toBe("editor_busy");
    expect(error.data).toMatchObject({ scenes: ["res://main.tscn"] });
    expect((await session.fail("reload_project", { restart: true, save: true, discard_unsaved: true })).code).toBe(
      "invalid_params",
    );
  });

  it("with save: true saves, restarts as a new headless process on its own LSP port, and reopens the scene", async () => {
    const oldPid = session.editor.pid;
    const lspBefore = /--lsp-port (\d+)/.exec(execArgs(oldPid))?.[1];
    const answer = await session.ok<{ restarting: boolean; old_pid: number }>("reload_project", { restart: true, save: true });
    expect(answer).toEqual({ restarting: true, old_pid: oldPid });
    const newPid = await newEditorPid(oldPid);
    await session.followRestart(newPid);
    expect(isAlive(oldPid)).toBe(false);
    const args = execArgs(newPid);
    expect(args).toContain("--headless");
    expect(/--lsp-port (\d+)/.exec(args)?.[1]).toBe(lspBefore);
    expect(fs.readFileSync(disk("res://main.tscn"), "utf8")).toContain('name="UnsavedEdit"');
    const state = await session.ok<{ any_unsaved: boolean }>("get_unsaved_state");
    expect(state.any_unsaved).toBe(false);
  });

  it("with discard_unsaved: true drops the changes and restarts", async () => {
    await session.ok("open_scene", { path: "res://main.tscn" });
    await session.ok("add_node", { scene: "res://main.tscn", parent: ".", type: "Node", name: "Dropped" });
    const oldPid = session.editor.pid;
    await session.ok("reload_project", { restart: true, discard_unsaved: true });
    await session.followRestart(await newEditorPid(oldPid));
    expect(fs.readFileSync(disk("res://main.tscn"), "utf8")).not.toContain("Dropped");
  });

  it("through the server tool: returns when the new editor answers, with its pid", async () => {
    const { ctx, client } = toolContext();
    try {
      const oldPid = session.editor.pid;
      const started = Date.now();
      const result = (await reloadProject.handler({ restart: true, save: false, discard_unsaved: false }, ctx)) as Record<string, unknown>;
      expect(result).toMatchObject({ restarted: true, previous_pid: oldPid });
      expect(result.pid).not.toBe(oldPid);
      expect(result.duration_ms).toBeLessThanOrEqual(Date.now() - started + 5);
      await session.followRestart(result.pid as number);
      // The tool's client is already connected to the new editor.
      expect((await client.call<{ any_unsaved: boolean }>("get_unsaved_state")).any_unsaved).toBe(false);
    } finally {
      client.close();
    }
  });
});

describe("reload_plugin", () => {
  it("reloads the plugin with changed scripts, and the server reconnects", async () => {
    const { ctx, client } = toolContext();
    try {
      const file = path.join(session.projectDir, "addons", "godot_mcp_max", "commands", "editor_commands.gd");
      fs.appendFileSync(file, "\n# reload marker\n");
      const before = endpointOf();
      const result = (await reloadPlugin.handler({}, ctx)) as Record<string, unknown>;
      expect(result).toMatchObject({ reloaded: true, plugin_version: before.plugin_version });
      expect(result.recompiled).toEqual(["res://addons/godot_mcp_max/commands/editor_commands.gd"]);
      const after = endpointOf();
      expect(after.pid).toBe(before.pid);
      expect(after.token).not.toBe(before.token);
      await session.reconnect(before.token);
      expect(await session.ok("get_unsaved_state")).toMatchObject({ any_unsaved: false });
    } finally {
      client.close();
    }
  });

  it("refuses and changes nothing when a changed plugin script does not compile", async () => {
    const file = path.join(session.projectDir, "addons", "godot_mcp_max", "commands", "editor_commands.gd");
    const good = fs.readFileSync(file, "utf8");
    fs.writeFileSync(file, good + "\nfunc broken( -> void:\n");
    try {
      const before = endpointOf();
      const error = await session.fail("reload_plugin");
      expect(error.code).toBe("invalid_params");
      expect(JSON.stringify(error.data)).toContain("editor_commands.gd");
      expect(endpointOf().token).toBe(before.token);
      expect(await session.ok("get_unsaved_state")).toMatchObject({ any_unsaved: false });
    } finally {
      fs.writeFileSync(file, good);
    }
  });

  it("works through the raw protocol: answers first, then a new plugin instance writes a new token", async () => {
    const before = endpointOf();
    expect(await session.ok("reload_plugin")).toEqual({ reloading: true, plugin_version: before.plugin_version, pid: before.pid });
    await session.reconnect(before.token);
    expect(await session.ok("reload_plugin_result")).toEqual({ reloaded: true, failed: [], recompiled: [] });
  });
});

function execArgs(pid: number): string {
  return execFileSync("ps", ["-o", "command=", "-p", String(pid)], { encoding: "utf8" });
}
