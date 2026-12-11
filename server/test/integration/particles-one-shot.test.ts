import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { BRIDGE_LINE, playGame } from "../helpers/runtime-tools.js";
import { startVisualSession, vis } from "../helpers/visual-tools.js";

// One-shot particle systems that emit when their scene is saved keep
// emitting = true: the editor turns emitting off when its preview shot ends,
// and the plugin turns it on again (core/one_shot_guard.gd).

const GPU3D = vis("oneshot_gpu3d.tscn");
const CPU2D = vis("oneshot_cpu2d.tscn");

interface Created {
  path: string;
  one_shot?: { plays_on_start: boolean; note: string };
  warnings: string[];
}

let session: ToolSession;

beforeAll(async () => {
  session = await startVisualSession(
    { "oneshot_gpu3d.tscn": "world", "oneshot_cpu2d.tscn": "canvas" },
    {
      mutate: (dir) => {
        const file = path.join(dir, "project.godot");
        let text = fs.readFileSync(file, "utf8");
        text = text.replace("[autoload]\n\n", `[autoload]\n\n${BRIDGE_LINE}\n`);
        text += '\n[editor]\n\nrun/main_run_args="--headless"\n';
        fs.writeFileSync(file, text);
      },
    },
  );
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop();
});

const sceneText = (scene: string): string => fs.readFileSync(path.join(session.projectDir, scene.replace("res://", "")), "utf8");
/** The [node] block of a node in a saved scene. */
const nodeBlock = (scene: string, name: string): string => {
  const text = sceneText(scene);
  const start = text.indexOf(`[node name="${name}"`);
  const end = text.indexOf("\n[", start + 1);
  return text.slice(start, end < 0 ? undefined : end);
};
const emitting = async (nodePath: string): Promise<boolean> =>
  (await session.ok<{ properties: Record<string, { value: unknown }> }>("get_node_properties", { path: nodePath, names: ["emitting"] })).properties.emitting
    ?.value as boolean;
const armed = async (): Promise<string[]> => (await session.ok<{ armed_paths: string[] }>("internal.one_shot_guard")).armed_paths;

describe("one-shot particles", () => {
  it("a one-shot system is saved emitting after the editor's preview shot ended", async () => {
    // Pop's shot lasts 4 s, so the running game test sees it finish.
    for (const [scene, kind, name, lifetime] of [
      [GPU3D, "gpu", "Boom", 0.9],
      [CPU2D, "cpu", "Pop", 4],
    ] as const) {
      await session.ok("open_scene", { path: scene });
      const created = await session.ok<Created>("create_particles", { preset: "explosion", kind, name, lifetime });
      expect(created.one_shot?.plays_on_start).toBe(true);
      expect(created.warnings.join(" ")).not.toContain("one-shot");
      expect(await armed()).toEqual([name]);
      // The preset's shot lasts about a second (a headless editor ends it at once).
      await sleep(2500);
      // Other edits do not disarm it.
      await session.ok("update_property", { path: name, property: "amount", value: 40 });
      expect(await armed()).toEqual([name]);
      await session.ok("save_scene");
      const block = nodeBlock(scene, name);
      expect(block).toContain("one_shot = true");
      expect(block, block).not.toContain("emitting = false");
    }
  });

  it("before a save, an armed system that is off is switched on", async () => {
    await session.ok("open_scene", { path: GPU3D });
    // Turned off without the undo history (as the editor's preview does).
    await session.ok("execute_editor_script", { code: 'EditorInterface.get_edited_scene_root().get_node("Boom").emitting = false\nreturn true' });
    await session.ok("save_scene");
    expect(nodeBlock(GPU3D, "Boom")).not.toContain("emitting = false");
    expect(await emitting("Boom")).toBe(true);
  });

  it("emitting turned off on purpose stays off and is saved off; turned on, it is kept on again", async () => {
    await session.ok("open_scene", { path: GPU3D });
    await session.ok("update_property", { path: "Boom", property: "emitting", value: false });
    expect(await armed()).toEqual([]);
    await sleep(1500);
    expect(await emitting("Boom")).toBe(false);
    await session.ok("save_scene");
    expect(nodeBlock(GPU3D, "Boom")).toContain("emitting = false");

    await session.ok("update_property", { path: "Boom", property: "emitting", value: true });
    expect(await armed()).toEqual(["Boom"]);
    await sleep(2000);
    await session.ok("save_scene");
    expect(nodeBlock(GPU3D, "Boom")).not.toContain("emitting = false");
  });

  it("a scene opened from disk arms its emitting one-shot systems", async () => {
    await session.restart();
    await session.ok("open_scene", { path: CPU2D });
    expect(await armed()).toEqual(["Pop"]);
  });

  it("in a running game the saved system plays its shot when the scene starts", async () => {
    await playGame(session, CPU2D);
    const shot = await session.ok<{ events: Array<{ signal: string }>; ended_by: string }>("watch_signals", {
      targets: [{ path: "Pop", signal: "finished" }],
      until: { signal_count: 1 },
      duration_ms: 8000,
    });
    // The game was started emitting; its one shot finishes once (about 4 s in) and is not replayed.
    expect(shot.ended_by).toBe("until");
    expect(await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "Pop", names: ["emitting"] })).toMatchObject({
      properties: { emitting: { value: false } },
    });
    // GPU particles need a renderer to play (a headless game ends the shot at once): the windowed
    // visual-pixels test plays a GPU explosion saved this way.
    await session.ok("stop_scene");
  });
});
