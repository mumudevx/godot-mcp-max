import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { playGame } from "../helpers/runtime-tools.js";
import { inGame, INPUT_ALLOWED_ERRORS, INPUT_MAIN, startInputSession } from "../helpers/input-tools.js";

// get_input_actions and set_input_action: the project's input map in the
// editor, in project.godot, in the Input Map tab, after an editor restart and
// in running games.

interface InputEventJson {
  type: string;
  text: string;
  [key: string]: unknown;
}

interface Action {
  name: string;
  deadzone: number;
  builtin: boolean;
  overridden: boolean;
  events: InputEventJson[];
}

interface SetResult {
  action: string;
  created?: boolean;
  updated?: boolean;
  removed?: boolean;
  events: InputEventJson[];
  deadzone: number;
  builtin: boolean;
  override: boolean;
  saved: boolean;
  applied_to_game: boolean;
  games?: number;
  not_present?: InputEventJson[];
}

let session: ToolSession;

beforeAll(async () => {
  session = await startInputSession();
});

afterAll(async () => {
  if (session?.editor.running) await session.ok("stop_scene");
  await session?.stop(INPUT_ALLOWED_ERRORS);
});

const actions = async (args: Record<string, unknown> = {}): Promise<Action[]> =>
  (await session.ok<{ actions: Action[]; total: number }>("get_input_actions", args)).actions;
const set = (args: Record<string, unknown>): Promise<SetResult> => session.ok<SetResult>("set_input_action", args);
const projectText = (): string => fs.readFileSync(path.join(session.projectDir, "project.godot"), "utf8");
const texts = (action: Action | SetResult | undefined): string[] => (action?.events ?? []).map((e) => e.text);
const tab = async (): Promise<string[]> => (await session.ok<{ actions: string[] }>("internal.input_map_tab")).actions;

describe("get_input_actions", () => {
  it("lists the project's actions with deadzones and events; built-in ui_* actions only on request", async () => {
    const list = await actions();
    expect(list.map((a) => a.name)).toEqual(["move_left", "move_right", "move_up", "move_down", "jump", "fire"]);
    const jump = list.find((a) => a.name === "jump") as Action;
    expect(jump).toMatchObject({ deadzone: 0.5, builtin: false, overridden: false });
    expect(jump.events).toEqual([
      expect.objectContaining({ type: "key", text: "Space", keycode: "Space", device: -1 }),
      expect.objectContaining({ type: "joypad_button", button: "a", device: -1 }),
    ]);
    const left = list.find((a) => a.name === "move_left") as Action;
    // The engine's text for the event: "A - Physical", or "A (Physical)" on Godot 4.5.
    expect(left.events[0]).toMatchObject({ type: "key", text: expect.stringMatching(/^A (- Physical|\(Physical\))$/), physical_keycode: "A" });
    expect(left.events[1]).toMatchObject({ type: "joypad_motion", axis: "left_x", axis_value: -1 });
    expect(list.find((a) => a.name === "fire")?.events[0]).toMatchObject({ type: "mouse_button", button: "left" });

    const all = await actions({ include_builtin: true });
    expect(all.length).toBeGreaterThan(60);
    expect(all.find((a) => a.name === "ui_accept")).toMatchObject({ builtin: true, overridden: false, deadzone: 0.5 });
    expect(all.some((a) => a.name.includes("."))).toBe(false);
    expect((await actions({ filter: "MOVE" })).map((a) => a.name)).toEqual(["move_left", "move_right", "move_up", "move_down"]);
    expect((await session.fail("get_input_actions", { game: true })).code).toBe("game_not_running");
  });
});

describe("set_input_action", () => {
  it("creates an action: saved in the editor's format, listed in the Input Map tab, kept by a fresh editor and seen by a game started later", async () => {
    const created = await set({ action: "dash", events: ["Shift - Physical", "joy_b", { type: "mouse_button", button: "right" }] });
    expect(created).toMatchObject({ action: "dash", created: true, deadzone: 0.2, builtin: false, saved: true, applied_to_game: false });
    expect(created.events.map((e) => e.type)).toEqual(["key", "joypad_button", "mouse_button"]);
    const text = projectText();
    const block = text.slice(text.indexOf("dash={"), text.indexOf("\n}\n", text.indexOf("dash={")) + 2);
    expect(block.startsWith('dash={\n"deadzone": 0.2,\n"events": [Object(InputEventKey,')).toBe(true);
    expect(block).toContain('"physical_keycode":4194325');
    expect(block).toContain("\n, Object(InputEventJoypadButton,");
    expect(block).toContain('"button_index":1');
    expect(block.endsWith("]\n}")).toBe(true);
    expect(await tab()).toContain("dash");

    await session.restart();
    const after = (await actions()).find((a) => a.name === "dash");
    expect(texts(after)).toEqual(texts(created));
    expect(await tab()).toContain("dash");

    await playGame(session, INPUT_MAIN);
    expect(texts((await actions({ game: true })).find((a) => a.name === "dash"))).toEqual(texts(created));
    const press = await session.ok<{ actions_triggered: string[] }>("simulate_key", { key: "Shift", action: "press" });
    expect(press.actions_triggered).toContain("dash");
    expect(await inGame(session, 'return Input.is_action_pressed("dash")')).toBe(true);
    await session.ok("simulate_key", { release_all: true });
  });

  it("changes a running game's input map at once (apply_to_game), or only the project with apply_to_game false", async () => {
    const added = await set({ action: "dash", add_events: ["K", "joy_b"] });
    expect(added).toMatchObject({ updated: true, applied_to_game: true, games: 1 });
    // joy_b was there already: not added twice.
    expect(texts(added).filter((t) => t.startsWith("Joypad Button 1"))).toHaveLength(1);
    expect((await session.ok<{ actions_triggered: string[] }>("simulate_key", { key: "K" })).actions_triggered).toContain("dash");

    const removed = await set({ action: "dash", remove_events: ["K", "joy_x"], deadzone: 0.4 });
    expect(removed.not_present?.map((e) => e.type)).toEqual(["joypad_button"]);
    expect(removed.deadzone).toBe(0.4);
    expect((await session.ok<{ actions_triggered: string[] }>("simulate_key", { key: "K" })).actions_triggered).not.toContain("dash");
    expect((await actions({ game: true })).find((a) => a.name === "dash")?.deadzone).toBe(0.4);

    const quiet = await set({ action: "secret", events: ["L"], apply_to_game: false });
    expect(quiet).toMatchObject({ created: true, applied_to_game: false });
    expect((await session.fail("simulate_action", { action: "secret" })).code).toBe("not_found");
    expect((await actions()).some((a) => a.name === "secret")).toBe(true);
    expect((await actions({ game: true })).some((a) => a.name === "secret")).toBe(false);

    const replaced = await set({ action: "secret", events: ["mouse_middle", "joy_left_y+"] });
    expect(replaced.events.map((e) => e.type)).toEqual(["mouse_button", "joypad_motion"]);
    expect((await actions({ game: true })).find((a) => a.name === "secret")?.events).toHaveLength(2);
  });

  it("removes a custom action from the file and the game; a built-in action gets an override without events", async () => {
    expect(await set({ action: "secret", remove: true })).toMatchObject({ removed: true, builtin: false, events: [] });
    expect(projectText()).not.toContain("secret={");
    expect((await actions()).some((a) => a.name === "secret")).toBe(false);
    expect((await session.fail("simulate_action", { action: "secret" })).code).toBe("not_found");
    expect(await tab()).not.toContain("secret");

    const builtin = await set({ action: "ui_accept", remove: true });
    expect(builtin).toMatchObject({ removed: true, builtin: true, override: true, events: [] });
    expect(projectText()).toMatch(/ui_accept=\{\n"deadzone": 0\.5,\n"events": \[\]\n\}/);
    expect((await actions()).find((a) => a.name === "ui_accept")).toMatchObject({ builtin: true, overridden: true, events: [] });
    expect((await session.ok<{ actions_triggered: string[] }>("simulate_key", { key: "Enter" })).actions_triggered).not.toContain("ui_accept");
    // The engine's events can be set again.
    await set({ action: "ui_accept", events: ["Enter", "Kp Enter", "Space"] });
    expect((await session.ok<{ actions_triggered: string[] }>("simulate_key", { key: "Enter" })).actions_triggered).toContain("ui_accept");
  });

  it("refuses bad names, unknown events, missing actions and empty changes", async () => {
    for (const name of ["a/b", "x:y", "k=v", 'q"', "  "]) {
      expect((await session.fail("set_input_action", { action: name, events: ["W"] })).code).toBe("invalid_params");
    }
    const typo = await session.fail("set_input_action", { action: "dash", add_events: ["Shfit"] });
    expect(typo.code).toBe("invalid_params");
    expect(typo.data?.suggestions).toContain("Shift");
    expect((await session.fail("set_input_action", { action: "dash", add_events: [{ type: "touch" }] })).code).toBe("invalid_params");
    const missing = await session.fail("set_input_action", { action: "dahs", remove: true });
    expect(missing.code).toBe("not_found");
    expect(missing.data?.suggestions).toContain("dash");
    const nothing = await session.fail("set_input_action", { action: "dash" });
    expect(nothing.code).toBe("invalid_params");
    expect((nothing.data?.current as Action).name).toBe("dash");
    expect((await session.fail("set_input_action", { action: "dash", remove: true, events: ["W"] })).code).toBe("invalid_params");
    expect((await session.fail("set_input_action", { action: "dash", deadzone: 2 })).code).toBe("invalid_params");
    // Nothing changed.
    expect((await actions()).find((a) => a.name === "dash")?.deadzone).toBe(0.4);
  });
});
