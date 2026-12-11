// The audio tools: the bus layout (get_audio_bus_layout, add_audio_bus,
// set_audio_bus, add_audio_bus_effect) as a project-level edit in the global
// history, audio players (add_audio_player, get_audio_info) as scene edits,
// and what they make in a running (headless, Dummy driver) game.
import fs from "node:fs";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { addAudioFixture, until, type SystemsEdit } from "../helpers/systems-tools.js";

const STAGE = "res://audio/stage.tscn";
const PLAYERS = "res://audio/players.tscn";
const RUN = "res://audio/run.tscn";
const LAYOUT = "res://default_bus_layout.tres";

interface Effect {
  index: number;
  class: string;
  enabled: boolean;
  properties: Record<string, unknown>;
}

interface Bus {
  index: number;
  name: string;
  volume_db: number;
  send: string;
  mute: boolean;
  solo: boolean;
  bypass_effects: boolean;
  effects: Effect[];
}

interface Layout {
  layout_file: string;
  layout_file_exists: boolean;
  buses: Bus[];
  used_by: Record<string, string[]>;
  problems: Array<Record<string, string>>;
}

interface LayoutEdit {
  layout_file: string;
  saved: boolean;
  undo_action: string;
}

interface BusResult extends LayoutEdit {
  bus: Bus | null;
  created?: boolean;
  changes?: Array<{ property: string; old_value: unknown; value: unknown }>;
  updated_players?: Array<{ scene: string; path: string; old_bus: string; bus: string; marked_unsaved: boolean }>;
  stale_players?: Array<{ scene: string; path?: string; bus: string }>;
}

interface PlayerResult extends SystemsEdit {
  path: string;
  class: string;
  created: boolean;
  stream: { path?: string; class: string; length: number; loops: boolean | null; streams?: string[] } | null;
  bus: string;
}

interface GlobalHistory {
  history_count: number;
  current_action: string;
  has_undo: boolean;
  has_redo: boolean;
}

describe("audio tools", () => {
  let session: ToolSession;
  const layoutFile = (): string => path.join(session.projectDir, "default_bus_layout.tres");
  const layout = (): Promise<Layout> => session.ok<Layout>("get_audio_bus_layout");
  const names = async (): Promise<string[]> => (await layout()).buses.map((b) => b.name);

  /** A layout call that must fail: neither the layout, its file nor the global history change. */
  async function refused(method: string, params: Record<string, unknown>, code?: string): Promise<{ code: string; message: string; hint?: string; data?: unknown }> {
    const before = await layout();
    const file = fs.existsSync(layoutFile()) ? fs.readFileSync(layoutFile(), "utf8") : null;
    const history = await session.ok<GlobalHistory>("internal.global_history");
    const err = await session.fail(method, params);
    if (code) expect(err.code, JSON.stringify(err)).toBe(code);
    expect(await layout()).toEqual(before);
    expect(fs.existsSync(layoutFile()) ? fs.readFileSync(layoutFile(), "utf8") : null).toBe(file);
    expect(await session.ok<GlobalHistory>("internal.global_history")).toEqual(history);
    return err;
  }

  beforeAll(async () => {
    session = await startRuntimeSession({
      mutate: (dir) => {
        addAudioFixture(dir);
        fs.copyFileSync(path.join(dir, "audio", "stage.tscn"), path.join(dir, "audio", "players.tscn"));
        fs.copyFileSync(path.join(dir, "audio", "stage.tscn"), path.join(dir, "audio", "run.tscn"));
      },
    });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  describe("bus layout", () => {
    it("starts with Master only and reports a player saved on a bus that does not exist", async () => {
      await session.ok("open_scene", { path: STAGE });
      const start = await layout();
      expect(start).toMatchObject({ layout_file: LAYOUT, layout_file_exists: false });
      expect(start.buses).toEqual([{ index: 0, name: "Master", volume_db: 0, send: "", mute: false, solo: false, bypass_effects: false, effects: [] }]);
      expect(start.used_by).toEqual({ Master: ["Ambience"], Music: ["Music"] });
      expect(start.problems).toEqual([{ path: "Music", problem: expect.stringMatching(/saved on bus Music, which does not exist/) }]);
    });

    it("adds a bus with effects: one global undo step; the file, the editor and a fresh editor agree", async () => {
      const before = await session.ok<GlobalHistory>("internal.global_history");
      const added = await session.ok<BusResult>("add_audio_bus", { name: "SFX", volume_db: -3, effects: [{ effect: "reverb", preset: "hall" }, "limiter"] });
      expect(added).toMatchObject({ created: true, layout_file: LAYOUT, saved: true, undo_action: "Add audio bus SFX" });
      expect(added.bus).toMatchObject({ index: 1, name: "SFX", volume_db: -3, send: "Master" });
      expect(added.bus?.effects.map((e) => e.class)).toEqual(["AudioEffectReverb", "AudioEffectHardLimiter"]);
      expect(added.bus?.effects[0]?.properties.room_size as number).toBeCloseTo(0.8, 5);
      const history = await session.ok<GlobalHistory>("internal.global_history");
      expect(history.history_count).toBe(before.history_count + 1);
      expect(history.current_action).toBe("Add audio bus SFX");
      const file = fs.readFileSync(layoutFile(), "utf8");
      expect(file).toMatch(/bus\/1\/name = &"SFX"/);
      expect(file).toMatch(/bus\/1\/volume_db = -3/);
      expect(file).toMatch(/AudioEffectReverb/);
      const live = await layout();

      expect(await session.ok("internal.undo", { history: "global" })).toMatchObject({ done: true, action: "Add audio bus SFX" });
      expect(await names()).toEqual(["Master"]);
      expect(fs.readFileSync(layoutFile(), "utf8")).not.toMatch(/SFX/);
      expect(await session.ok("internal.redo", { history: "global" })).toMatchObject({ done: true, action: "Add audio bus SFX" });
      expect(await layout()).toEqual(live);
      expect(fs.readFileSync(layoutFile(), "utf8")).toBe(file);

      await session.restart(RUNTIME_ALLOWED_ERRORS);
      const fresh = await layout();
      expect(fresh.buses).toEqual(live.buses);
    });

    it("adds effects by short name, class name and preset; unknown settings are refused with the property list", async () => {
      const eq = await session.ok<{ bus: string; effect: Effect }>("add_audio_bus_effect", { bus: "SFX", effect: "eq", bands: 21, index: 0 });
      expect(eq.effect).toMatchObject({ index: 0, class: "AudioEffectEQ21", enabled: true });
      const delay = await session.ok<{ effect: Effect }>("add_audio_bus_effect", { bus: 1, effect: "AudioEffectDelay", preset: "echo", properties: { dry: 0.5 }, enabled: false });
      expect(delay.effect).toMatchObject({ class: "AudioEffectDelay", enabled: false });
      expect(delay.effect.properties).toMatchObject({ tap1_delay_ms: 250, dry: 0.5, feedback_active: true });
      const compressor = await session.ok<{ effect: Effect }>("add_audio_bus_effect", { bus: "SFX", effect: "compressor", preset: "gentle" });
      expect(compressor.effect.properties).toMatchObject({ threshold: -18, ratio: 2.5 });
      const unknown = await refused("add_audio_bus_effect", { bus: "SFX", effect: "reverb", properties: { size: 1 } }, "invalid_params");
      expect(unknown.hint).toMatch(/room_size/);
      await refused("add_audio_bus_effect", { bus: "SFX", effect: "wobble" }, "invalid_params");
      await refused("add_audio_bus_effect", { bus: "SFX", effect: "reverb", preset: "stadium" }, "invalid_params");
      await refused("add_audio_bus_effect", { bus: "SFX", effect: "amplify", preset: "loud" }, "invalid_params");
      await refused("add_audio_bus_effect", { bus: "Nope", effect: "reverb" }, "not_found");
      await refused("add_audio_bus_effect", { bus: 9, effect: "reverb" }, "not_found");
      await refused("add_audio_bus_effect", { bus: "SFX", effect: "reverb", properties: { wet: "very" } }, "invalid_params");
      await refused("add_audio_bus_effect", { bus: "SFX", effect: "eq", bands: 7 }, "invalid_params");
    });

    it("changes a bus: volume, sends, effects, order; Master and send loops are protected", async () => {
      await session.ok("add_audio_bus", { name: "Music" });
      await session.ok("add_audio_bus", { name: "Voice", send: "SFX" });
      const changed = await session.ok<BusResult>("set_audio_bus", { bus: "SFX", volume_db: -6, mute: true, set_effect: { index: 1, properties: { wet: 0.5 }, enabled: false }, remove_effect: 3 });
      expect(changed.changes?.map((c) => c.property)).toEqual(["volume_db", "mute", "effects[1].enabled", "effects[1].wet", "effects[3]"]);
      expect(changed.bus).toMatchObject({ volume_db: -6, mute: true });
      expect(changed.bus?.effects[1]).toMatchObject({ class: "AudioEffectReverb", enabled: false, properties: { wet: 0.5 } });
      // Undo restores the reverb's old settings: the effect was replaced by a copy.
      await session.ok("internal.undo", { history: "global" });
      const restored = (await layout()).buses.find((b) => b.name === "SFX");
      expect(restored?.effects[1]?.properties.wet as number).toBeCloseTo(0.35, 5);
      expect(restored?.effects).toHaveLength(5);
      await session.ok("internal.redo", { history: "global" });

      const moved = await session.ok<BusResult>("set_audio_bus", { bus: "Music", index: 1 });
      expect(moved.bus?.index).toBe(1);
      expect(await names()).toEqual(["Master", "Music", "SFX", "Voice"]);
      await session.ok("set_audio_bus", { bus: "Voice", send: "Music" });

      expect((await refused("set_audio_bus", { bus: "Master", name: "Main" }, "invalid_params")).message).toMatch(/Master cannot be renamed/);
      await refused("set_audio_bus", { bus: 0, remove: true }, "invalid_params");
      await refused("set_audio_bus", { bus: "Master", index: 2 }, "invalid_params");
      expect((await refused("set_audio_bus", { bus: "Music", send: "Voice" }, "invalid_params")).message).toMatch(/can only send to a bus before it/);
      await refused("set_audio_bus", { bus: "Music", send: "Music" }, "invalid_params");
      await refused("set_audio_bus", { bus: "Music", send: "Nope" }, "not_found");
      // Moving SFX after Voice would leave nothing broken, moving Music after Voice breaks Voice's send.
      expect((await refused("set_audio_bus", { bus: "Music", index: 3 }, "invalid_params")).message).toMatch(/breaks a send/);
      await refused("set_audio_bus", { bus: "SFX", name: "Music" }, "already_exists");
      await refused("set_audio_bus", { bus: "SFX" }, "invalid_params");
      await refused("set_audio_bus", { bus: "SFX", volume_db: 50 }, "invalid_params");
      await refused("set_audio_bus", { bus: "SFX", remove_effect: 9 }, "invalid_params");
      await refused("set_audio_bus", { bus: "SFX", set_effect: { index: 0, properties: { nope: 1 } } }, "invalid_params");
      await refused("set_audio_bus", { bus: "SFX", remove: true, volume_db: 1 }, "invalid_params");
      await refused("add_audio_bus", { name: "SFX" }, "already_exists");
      await refused("add_audio_bus", { name: "Late", index: 1, send: "SFX" }, "invalid_params");
      await refused("add_audio_bus", { name: " padded" }, "invalid_params");
    });

    it("renames a bus: players of open scenes move with it in the same step, other scene files are listed", async () => {
      await session.ok("add_audio_bus", { name: "Old" });
      await session.ok("open_scene", { path: STAGE });
      await session.ok("add_audio_player", { parent: ".", name: "Beeper", bus: "Old" });
      await session.ok("save_scene");
      const renamed = await session.ok<BusResult>("set_audio_bus", { bus: "Old", name: "Older" });
      expect(renamed.updated_players).toEqual([{ scene: STAGE, path: "Beeper", old_bus: "Old", bus: "Older", marked_unsaved: true }]);
      expect(renamed.stale_players).toEqual([{ scene: "res://audio/other.tscn", bus: "Old" }]);
      expect(node(await dump(session), "Beeper").properties.bus).toBe("Older");
      expect((await dump(session)).unsaved).toBe(true);
      await session.ok("internal.undo", { history: "global" });
      expect(node(await dump(session), "Beeper").properties.bus).toBe("Old");
      await session.ok("internal.redo", { history: "global" });
      await session.ok("save_scene");
      expect(nodeBlock(fs.readFileSync(path.join(session.projectDir, "audio", "stage.tscn"), "utf8"), "Beeper", ".")).toMatch(/bus = &"Older"/);
      // Removing a bus that players use needs confirm.
      const refusedRemove = await refused("set_audio_bus", { bus: "Older", remove: true }, "invalid_params");
      expect(refusedRemove.hint).toMatch(/confirm/);
      const removed = await session.ok<BusResult>("set_audio_bus", { bus: "Older", remove: true, confirm: true });
      expect(removed.bus).toBeNull();
      expect(removed.stale_players).toEqual([{ scene: STAGE, path: "Beeper", bus: "Older" }]);
      expect(await names()).not.toContain("Older");
      await reopenClean(session, STAGE);
    });
  });

  describe("players", () => {
    it("adds a positional 3D player on a bus as one undo step", async () => {
      await editCycle<PlayerResult>(session, {
        scene: PLAYERS,
        call: () => session.ok<PlayerResult>("add_audio_player", { parent: "World", name: "Steps", stream: "res://audio/step.wav", bus: "SFX", volume_db: -4, max_distance: 30, attenuation: "logarithmic", unit_size: 5, area_mask: [2], max_polyphony: 3 }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "World/Steps", class: "AudioStreamPlayer3D", created: true, bus: "SFX", stream: { path: "res://audio/step.wav", class: "AudioStreamWAV", loops: false }, warnings: [] });
          expect(result.stream?.length).toBeCloseTo(0.25, 2);
          expect(node(after, "World/Steps").properties).toMatchObject({ bus: "SFX", volume_db: -4, max_distance: 30, attenuation_model: 2, unit_size: 5, area_mask: 2, max_polyphony: 3 });
        },
        disk: (text) => {
          expect(nodeBlock(text, "Steps", "World")).toMatch(/stream = ExtResource\("\w+"\)/);
          expect(nodeBlock(text, "Steps", "World")).toMatch(/bus = &"SFX"/);
        },
      });
    });

    it("makes randomizer and playlist streams, picks the kind from the parent, and handles loop where it lives", async () => {
      await session.ok("open_scene", { path: STAGE });
      const random = await session.ok<PlayerResult>("add_audio_player", { parent: "Canvas", stream: { randomizer: ["res://audio/step.wav", "res://audio/step2.wav"], pitch_variation: 0.1, volume_variation: 2 } });
      expect(random).toMatchObject({ class: "AudioStreamPlayer2D", stream: { class: "AudioStreamRandomizer", streams: ["res://audio/step.wav", "res://audio/step2.wav"] } });
      const list = await session.ok<PlayerResult>("add_audio_player", { parent: ".", stream: { playlist: ["res://audio/hum.wav", "res://audio/pickup.wav"], shuffle: true }, loop: true });
      expect(list).toMatchObject({ class: "AudioStreamPlayer", stream: { class: "AudioStreamPlaylist", loops: true } });
      // A file that already does what loop asks is fine.
      await session.ok("add_audio_player", { parent: ".", stream: "res://audio/hum.wav", loop: false });
      await reopenClean(session, STAGE);
      await session.ok("open_scene", { path: STAGE });
      const loop = await rejected(session, "add_audio_player", { parent: ".", stream: "res://audio/hum.wav", loop: true }, "invalid_params");
      expect(loop.message).toMatch(/import setting/);
      expect(loop.hint).toMatch(/edit\/loop_mode/);
      expect((await rejected(session, "add_audio_player", { parent: ".", stream: "res://audio/notes.txt" }, "invalid_params")).hint).toMatch(/wait_for_import/);
      await rejected(session, "add_audio_player", { parent: ".", stream: "res://audio/missing.wav" }, "not_found");
      await rejected(session, "add_audio_player", { parent: ".", bus: "Nope" }, "not_found");
      await rejected(session, "add_audio_player", { parent: ".", max_distance: 10 }, "invalid_params");
      await rejected(session, "add_audio_player", { parent: "Canvas", unit_size: 10 }, "invalid_params");
      await rejected(session, "add_audio_player", { parent: ".", loop: true }, "invalid_params");
      await rejected(session, "add_audio_player", { parent: ".", stream: { randomizer: [] } }, "invalid_params");
      await rejected(session, "add_audio_player", { parent: ".", stream: { playlist: ["res://audio/step.wav"], shuffle: "yes" } }, "invalid_params");
      await rejected(session, "add_audio_player", { parent: ".", name: "Ambience" }, "already_exists");
      await rejected(session, "add_audio_player", { parent: "World", attenuation: "loud" }, "invalid_params");
    });

    it("reports players, listeners and problems", async () => {
      await session.ok("open_scene", { path: STAGE });
      const info = await session.ok<{ players: Array<Record<string, unknown>>; listeners: unknown[]; problems: Array<{ path: string; problem: string }> }>("get_audio_info", {});
      expect(info.players.find((p) => p.path === "Ambience")).toMatchObject({ class: "AudioStreamPlayer", bus: "Master", bus_exists: true, stream: { path: "res://audio/hum.wav" } });
      expect(info.players.find((p) => p.path === "Music")).toMatchObject({ bus: "Music", bus_exists: true });
      expect(info.listeners).toEqual([{ path: "World/Listener", class: "AudioListener3D", current: false }]);
      expect(info.problems).toContainEqual({ path: "Music", problem: "has no stream" });
      const one = await session.ok<{ players: unknown[] }>("get_audio_info", { path: "World" });
      expect(one.players).toEqual([]);
    });
  });

  describe("in the game", () => {
    it("a player made by the tools plays on its bus; the bus exists in the game with its volume and effects", async () => {
      await session.ok("add_audio_bus", { name: "Game", volume_db: -9, effects: [{ effect: "reverb", preset: "cave" }] });
      await session.ok("open_scene", { path: RUN });
      await session.ok("add_audio_player", { parent: ".", name: "Loop", stream: { playlist: ["res://audio/hum.wav"], loop: true }, bus: "Game", autoplay: true });
      await session.ok("save_scene");
      await playGame(session, RUN);
      const state = await until("the player to play", async () => {
        const read = await session.ok<{ players: Array<{ path: string; playing: boolean; position: number; bus: string }>; buses: Array<{ name: string; volume_db: number; peak_db: number; effects: Array<{ class: string }> }>; driver: { name: string } }>("get_audio_info", { game: true });
        const loop = read.players.find((p) => p.path === "Loop");
        return loop?.playing && loop.position > 0 ? read : undefined;
      });
      expect(state.driver.name).toBe("Dummy");
      expect(state.players.find((p) => p.path === "Loop")).toMatchObject({ playing: true, bus: "Game" });
      const bus = state.buses.find((b) => b.name === "Game");
      expect(bus).toMatchObject({ volume_db: -9, effects: [{ class: "AudioEffectReverb" }] });
      await until("the bus to show a level", async () => {
        const read = await session.ok<{ buses: Array<{ name: string; peak_db: number }> }>("get_audio_info", { game: true });
        return (read.buses.find((b) => b.name === "Game")?.peak_db ?? -200) > -60 ? true : undefined;
      });
      expect((await session.ok<{ players: Array<{ path: string; playing: boolean }> }>("get_audio_info", { game: true })).players.find((p) => p.path === "Ambience")?.playing).toBe(false);
    });
  });
});
