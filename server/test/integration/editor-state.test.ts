import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { NODE_ERRORS, NODES, startNodeSession } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { LEVEL } from "../helpers/node-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { describeSince } from "../helpers/version-gate.js";
import { eventually } from "../helpers/eventually.js";

interface Signal {
  name: string;
  arguments: Array<{ name: string; type: string }>;
  defined_in: string;
  connections: Array<{ target: unknown; method: string; flags: number; binds: unknown[]; unbinds: number; saved: boolean }>;
}

interface Signals {
  path: string;
  type: string;
  script?: string;
  scene: string | null;
  signals: Signal[];
  editor_connections_hidden?: number;
}

interface Unsaved {
  scenes: Array<{ path: string | null; root: string; unsaved: boolean; current: boolean }>;
  scripts: Array<{ path: string; unsaved: boolean }> | null;
  any_unsaved: boolean;
}

interface Dialog {
  class: string;
  title: string;
  text: string;
}

let session: ToolSession;

beforeAll(async () => {
  session = await startNodeSession();
});

afterAll(async () => {
  await session?.stop(NODE_ERRORS);
});

const visibleDialogs = async (): Promise<Dialog[]> => (await session.ok<{ dialogs: Dialog[] }>("internal.visible_dialogs")).dialogs;

describe("get_signals", () => {
  it("lists a node's signals with arguments, declaring class and saved connections", async () => {
    const result = await session.ok<Signals>("get_signals", { scene: NODES, path: "Timer" });
    expect(result).toMatchObject({ path: "Timer", type: "Timer", scene: NODES });
    const timeout = result.signals.find((s) => s.name === "timeout");
    expect(timeout).toMatchObject({ arguments: [], defined_in: "Timer" });
    expect(timeout?.connections).toEqual(
      expect.arrayContaining([
        { target: "Receiver", method: "_on_timeout", flags: 2, binds: [], unbinds: 0, saved: true },
        { target: "World/Mover", method: "_on_timeout", flags: 2, binds: [], unbinds: 0, saved: true },
      ]),
    );
    expect(result.signals.find((s) => s.name === "ready")?.defined_in).toBe("Node");
  });

  it("reports script signals with typed arguments and the script that declares them", async () => {
    const result = await session.ok<Signals>("get_signals", { scene: NODES, path: "Receiver", include_inherited: false });
    expect(result.script).toBe("res://node_fixture/receiver.gd");
    expect(result.signals.map((s) => s.name)).toEqual(["fired"]);
    expect(result.signals[0]).toMatchObject({
      arguments: [{ name: "amount", type: "int" }],
      defined_in: "res://node_fixture/receiver.gd",
    });
  });

  it("filters by name and connection, and hides the editor's own connections", async () => {
    const connected = await session.ok<Signals>("get_signals", { scene: NODES, path: "Timer", connected_only: true });
    expect(connected.signals.map((s) => s.name)).toEqual(["timeout"]);
    expect(connected.editor_connections_hidden).toBeGreaterThan(0);
    const filtered = await session.ok<Signals>("get_signals", { scene: NODES, path: "Timer", filter: "TREE_E" });
    expect(filtered.signals.map((s) => s.name).sort()).toEqual(["tree_entered", "tree_exited", "tree_exiting"]);
  });

  it("a missing node is not_found; a missing path is invalid_params", async () => {
    expect((await session.fail("get_signals", { scene: NODES, path: "Nope" })).code).toBe("not_found");
    expect((await session.fail("get_signals", { scene: NODES })).code).toBe("invalid_params");
  });
});

describe("get_unsaved_state and save_all", () => {
  it("lists unsaved scenes and scripts, and save_all saves them without a dialog", async () => {
    await session.ok("open_scene", { path: LEVEL });
    await session.ok("add_node", { scene: LEVEL, parent: ".", type: "Node2D", name: "SavedByAll" });
    await session.ok("open_scene", { path: NODES });
    await session.ok("add_node", { scene: NODES, parent: ".", type: "Node", name: "AlsoSaved" });
    await session.ok("internal.open_script", { path: "res://node_fixture/stats.gd" });
    await session.ok("internal.mark_script_unsaved", { path: "res://node_fixture/stats.gd" });
    const before = await session.ok<Unsaved>("get_unsaved_state");
    expect(before.any_unsaved).toBe(true);
    expect(before.scenes).toEqual(
      expect.arrayContaining([
        { path: LEVEL, root: "Level", unsaved: true, current: false },
        { path: NODES, root: "Nodes", unsaved: true, current: true },
      ]),
    );
    // Script buffers can be read and saved from Godot 4.7 (ScriptEditor
    // get_unsaved_files, save_all_scripts); before it scripts is null.
    const scripts = godotAtLeast("4.7");
    if (scripts) expect(before.scripts).toContainEqual({ path: "res://node_fixture/stats.gd", unsaved: true });
    else expect(before).toMatchObject({ scripts: null, note: expect.stringMatching(/4\.7/) });

    const saved = await session.ok<{ saved_scenes: string[]; saved_scripts: string[]; skipped: unknown[] }>("save_all");
    expect(saved.saved_scenes.sort()).toEqual([NODES, LEVEL].sort());
    expect(saved.saved_scripts).toEqual(scripts ? ["res://node_fixture/stats.gd"] : []);
    expect(saved.skipped).toEqual([]);
    expect(await visibleDialogs()).toEqual([]);

    const after = await session.ok<Unsaved>("get_unsaved_state");
    expect(after.any_unsaved).toBe(false);
    expect(after.scenes.find((s) => s.current)?.path).toBe(NODES);
    const disk = (res: string): string => fs.readFileSync(path.join(session.projectDir, res.replace("res://", "")), "utf8");
    expect(disk(LEVEL)).toContain('name="SavedByAll"');
    expect(disk(NODES)).toContain('name="AlsoSaved"');
    if (scripts) expect(disk("res://node_fixture/stats.gd")).toContain("# unsaved edit");
  });

  it("with nothing unsaved saves nothing", async () => {
    const saved = await session.ok("save_all");
    if (godotAtLeast("4.7")) expect(saved).toEqual({ saved_scenes: [], saved_scripts: [], skipped: [] });
    else expect(saved).toEqual({ saved_scenes: [], saved_scripts: [], skipped: [], note: expect.stringMatching(/4\.7/) });
  });

  it("skips and lists a scene that was never saved", async () => {
    await session.ok("internal.new_unsaved_scene", { name: "Fresh" });
    const state = await session.ok<Unsaved>("get_unsaved_state");
    expect(state.scenes).toContainEqual({ path: null, root: "Fresh", unsaved: true, current: true });
    const saved = await session.ok<{ saved_scenes: string[]; skipped: Array<{ root: string; reason: string }> }>("save_all");
    expect(saved.saved_scenes).toEqual([]);
    expect(saved.skipped).toEqual([{ root: "Fresh", reason: expect.stringMatching(/never been saved/) }]);
    expect(await visibleDialogs()).toEqual([]);
    await session.ok("internal.close_scene", {});
  });
});

describe("show_editor_dock", () => {
  it("shows main screens by name, without case", async () => {
    expect(await session.ok("show_editor_dock", { name: "script" })).toEqual({ shown: "Script", kind: "main_screen" });
    expect(await session.ok("show_editor_dock", { name: "3D" })).toEqual({ shown: "3D", kind: "main_screen" });
  });

  it.skipIf(godotAtLeast("4.6"))("refuses docks before Godot 4.6 (no EditorDock) with unsupported_version", async () => {
    const error = await session.fail("show_editor_dock", { name: "inspector" });
    expect(error).toMatchObject({ code: "unsupported_version", data: { needed: "4.6" } });
    expect((error.data as { available: string[] }).available).toEqual(expect.arrayContaining(["2D", "3D", "Script"]));
  });
});

describeSince("4.6", "docks and bottom panels use the EditorDock API")("show_editor_dock with docks", () => {
  it("shows docks and bottom panels by name, without case", async () => {
    expect(await session.ok("show_editor_dock", { name: "inspector" })).toEqual({ shown: "Inspector", kind: "dock" });
    expect(await session.ok("show_editor_dock", { name: "FILESYSTEM" })).toEqual({ shown: "FileSystem", kind: "dock" });
    expect(await session.ok("show_editor_dock", { name: "output" })).toEqual({ shown: "Output", kind: "bottom_panel" });
    expect(await session.ok("show_editor_dock", { name: "Debugger" })).toEqual({ shown: "Debugger", kind: "bottom_panel" });
    expect(await session.ok("show_editor_dock", { name: "node" })).toEqual({ shown: "Signals", kind: "dock" });
  });

  it("an unknown name is not_found with the available names", async () => {
    const error = await session.fail("show_editor_dock", { name: "Nope" });
    expect(error.code).toBe("not_found");
    const available = (error.data as { available: string[] }).available;
    expect(available).toEqual(expect.arrayContaining(["2D", "3D", "Script", "Game", "Inspector", "Output", "Scene", "FileSystem"]));
    expect((await session.fail("show_editor_dock", {})).code).toBe("invalid_params");
  });
});

describe("set_auto_dismiss", () => {
  it("is off by default and returns the state without arguments", async () => {
    expect(await session.ok("set_auto_dismiss")).toEqual({ enabled: false, action: "cancel", dismissed: [] });
  });

  it("leaves a blocking dialog open while off", async () => {
    const opened = await session.ok<{ id: number }>("internal.open_dialog", { kind: "confirm", title: "Stays" });
    await new Promise((resolve) => setTimeout(resolve, 400));
    expect(await session.ok("internal.dialog_state", { id: opened.id })).toMatchObject({ visible: true });
    await session.ok("set_auto_dismiss", { enabled: true });
    await eventually(async () => expect(await session.ok("internal.dialog_state", { id: opened.id })).toMatchObject({ visible: false, canceled: true }));
    await session.ok("set_auto_dismiss", { enabled: false });
  });

  it("closes the editor's own error dialog with accept and records it", async () => {
    await session.ok("set_auto_dismiss", { enabled: true, action: "accept" });
    await session.ok("execute_editor_script", { code: 'EditorInterface.open_scene_from_path("res://scene_fixture/broken.tscn")' });
    const deadline = Date.now() + 3_000;
    let state = await session.ok<{ dismissed: Array<Record<string, unknown>> }>("set_auto_dismiss");
    while (!state.dismissed.some((d) => d.title === "Alert!") && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 100));
      state = await session.ok("set_auto_dismiss");
    }
    expect(state.dismissed).toContainEqual({
      time: expect.any(Number),
      title: "Alert!",
      text: "Error while parsing file 'broken.tscn'.",
      class: "AcceptDialog",
      action: "accept",
    });
    expect(await visibleDialogs()).toEqual([]);
    await session.ok("set_auto_dismiss", { enabled: false });
  });

  it("refuses an unknown action", async () => {
    expect((await session.fail("set_auto_dismiss", { enabled: true, action: "close" })).code).toBe("invalid_params");
  });
});
