import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean, sceneText, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { fileText, globalHistory } from "../helpers/resource-tools.js";
import {
  ANIMATION_ALLOWED_ERRORS,
  FLASH,
  ROBOT,
  SHARED_LIB,
  STAGE,
  anim,
  animationInfo,
  close,
  nums,
  startAnimationSession,
  trackKeys,
  type AnimationInfo,
  type CreateResult,
  type Key,
} from "../helpers/animation-tools.js";

// The AnimationPlayer tools: list_animations, create_animation,
// add_animation_track, set_animation_keyframe, get_animation_info and
// remove_animation, on the animation fixture (stage.tscn: a player with
// built-in animations, an animation file and a library file; robot.tscn: an
// imported glTF model whose animations are read-only).

interface ListResult {
  players: Array<{
    path: string;
    root_node: string;
    autoplay: string;
    inside_instance?: boolean;
    libraries: Array<{ name: string; path?: string; read_only: boolean; animations: Array<{ name: string; length: number; loop_mode: string; tracks: number; step: number }> }>;
  }>;
}

interface TrackResult extends EditFields {
  player: string;
  animation: string;
  track: { index: number; type: string; path: string; keys: Key[] };
  resource?: string;
  saved?: boolean;
}

interface KeyResult {
  player: string;
  animation: string;
  track: { index: number; type: string; path: string; keys: number };
  track_created: boolean;
  inserted: number;
  replaced: number;
  removed: number;
  keys_total: number;
  length: number;
  scene?: string;
  unsaved?: boolean;
  resource?: string;
  saved?: boolean;
  undo_action: string | null;
}

interface RemoveResult extends EditFields {
  player: string;
  removed: Record<string, unknown>;
  was_autoplay: boolean;
  referenced_by: Array<Record<string, unknown>>;
}

const COPY = anim("copy.tscn");
const KEYS = anim("keys.tscn");
const TRACKS = anim("tracks.tscn");
const REMOVE = anim("remove.tscn");
const RENAME = anim("rename.tscn");

describe("AnimationPlayer tools", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({ stageCopies: ["copy.tscn", "keys.tscn", "tracks.tscn", "remove.tscn", "rename.tscn"] });
  });

  afterAll(async () => {
    await session?.stop(ANIMATION_ALLOWED_ERRORS);
  });

  describe("list_animations", () => {
    it("lists every player with its libraries, built-in and saved in files", async () => {
      const list = await session.ok<ListResult>("list_animations", { scene: STAGE });
      expect(list.players.map((p) => p.path)).toEqual(["Other", "Player"]);
      const player = list.players[1];
      expect(player).toMatchObject({ path: "Player", root_node: "..", autoplay: "" });
      expect(player?.libraries.map((l) => [l.name, l.read_only, l.path ?? null])).toEqual([
        ["", false, null],
        ["shared", false, SHARED_LIB],
      ]);
      const builtIn = player?.libraries[0]?.animations ?? [];
      expect(builtIn.map((a) => a.name)).toEqual(["flash", "idle", "move"]);
      expect(builtIn.find((a) => a.name === "idle")).toMatchObject({ length: 1, loop_mode: "linear", tracks: 1 });
      expect(player?.libraries[1]?.animations.map((a) => a.name)).toEqual(["shared/bounce"]);
      const one = await session.ok<ListResult>("list_animations", { path: "Player", library: "shared" });
      expect(one.players).toHaveLength(1);
      expect(one.players[0]?.libraries.map((l) => l.name)).toEqual(["shared"]);
    });

    it("marks animations imported from a model as read-only and lists players inside instances", async () => {
      const list = await session.ok<ListResult>("list_animations", { scene: ROBOT });
      expect(list.players).toHaveLength(1);
      const player = list.players[0];
      expect(player?.path).toBe("Arm/AnimationPlayer");
      expect(player?.libraries[0]?.read_only).toBe(true);
      expect(player?.libraries[0]?.path).toMatch(/^res:\/\/animation\/robot_arm\.gltf::AnimationLibrary_/);
      expect(player?.libraries[0]?.animations.map((a) => a.name)).toEqual(["wave"]);
    });

    it("refuses a node that is not an AnimationPlayer, naming the players", async () => {
      const err = await session.fail("list_animations", { scene: STAGE, path: "Box" });
      expect(err.code).toBe("invalid_params");
      expect(JSON.stringify(err)).toContain("Player");
    });
  });

  describe("create_animation", () => {
    it("builds a whole animation with tracks of every type in one undoable call", async () => {
      await editCycle<CreateResult>(session, {
        scene: COPY,
        call: () =>
          session.ok<CreateResult>("create_animation", {
            player: "Player",
            name: "everything",
            length: 2,
            loop_mode: "pingpong",
            step: 0.1,
            tracks: [
              { node: "Dot", property: "position", keys: [{ time: 1, value: [10, 0] }, { time: 0, value: [0, 0] }] },
              { node: "Tint", property: "color", keys: [{ time: 0, value: "red" }, { time: 2, value: "#0000ff", transition: "ease_in" }] },
              { type: "position_3d", node: "Box", keys: [{ time: 0, value: [0, 0, 0] }, { time: 1, value: [1, 2, 3] }] },
              { type: "rotation_3d", node: "Box", keys: [{ time: 0, value: [0, 90, 0] }] },
              { type: "scale_3d", node: "Skeleton", property: "Mid", keys: [{ time: 0, value: [2, 2, 2] }] },
              { type: "blend_shape", node: "Face", property: "Smile", keys: [{ time: 0, value: 0 }, { time: 1, value: 1 }] },
              { type: "method", node: "Receiver", keys: [{ time: 0.5, method: "ping", args: [7] }] },
              { type: "bezier", node: "Dot", property: "position:y", keys: [{ time: 0, value: 0, out_handle: [0.2, 5] }, { time: 1, value: 10 }] },
              { type: "audio", node: "Sfx", keys: [{ time: 0, stream: anim("beep.tres") }] },
              { type: "animation", node: "Other", keys: [{ time: 0, animation: "spin" }] },
            ],
          }),
        live: async (result) => {
          expect(result).toMatchObject({ player: "Player", library: "", name: "everything", length: 2, loop_mode: "pingpong", created: true, overwritten: false });
          expect(result.tracks.map((t) => [t.type, t.path, t.keys])).toEqual([
            ["value", "Dot:position", 2],
            ["value", "Tint:color", 2],
            ["position_3d", "Box", 2],
            ["rotation_3d", "Box", 1],
            ["scale_3d", "Skeleton:Mid", 1],
            ["blend_shape", "Face:Smile", 2],
            ["method", "Receiver", 1],
            ["bezier", "Dot:position:y", 2],
            ["audio", "Sfx", 1],
            ["animation", "Other", 1],
          ]);
          const info = await animationInfo(session, "Player", "everything");
          expect(info.problems).toEqual([]);
          const keys = (i: number): Key[] => info.tracks[i]?.keys ?? [];
          // Keys are sorted by time whatever the order they were given in.
          expect(keys(0).map((k) => [k.time, k.value])).toEqual([
            [0, "Vector2(0, 0)"],
            [1, "Vector2(10, 0)"],
          ]);
          expect(keys(1)[0]?.value).toBe("Color(1, 0, 0, 1)");
          expect(keys(1)[1]).toMatchObject({ value: "Color(0, 0, 1, 1)", transition: 2 });
          expect(keys(2)[1]?.value).toBe("Vector3(1, 2, 3)");
          expect(close(nums(keys(3)[0]?.euler_degrees), [0, 90, 0])).toBe(true);
          expect(keys(6)[0]).toMatchObject({ time: 0.5, method: "ping", args: [7] });
          expect(keys(7)[0]).toMatchObject({ value: 0 });
          expect(nums(keys(7)[0]?.out_handle)).toEqual([0.2, 5]);
          expect(keys(8)[0]).toMatchObject({ stream: { $resource: anim("beep.tres"), class: "AudioStreamWAV" } });
          expect(keys(9)[0]).toMatchObject({ animation: "spin" });
        },
        disk: (text) => {
          expect(text).toContain('"method": &"ping"');
          expect(text).toContain('tracks/4/path = NodePath("Skeleton:Mid")');
        },
        allowedErrors: ANIMATION_ALLOWED_ERRORS,
      });
    });

    it("creates a player and a library when asked, and overwrites only with overwrite", async () => {
      await editCycle<CreateResult>(session, {
        scene: COPY,
        call: () => session.ok<CreateResult>("create_animation", { player: "Dot/Anim", create_player: true, name: "moves/hop", autoplay: true }),
        live: (result, after) => {
          expect(result).toMatchObject({ player: "Dot/Anim", player_created: true, library: "moves", name: "moves/hop", length: 1, library_created: true });
          expect(node(after, "Dot/Anim").class).toBe("AnimationPlayer");
          expect(node(after, "Dot/Anim").properties.autoplay).toBe("moves/hop");
        },
        restart: false,
      });
      const err = await rejected(session, "create_animation", { player: "Player", name: "idle" }, "already_exists");
      expect(err.hint).toContain("overwrite");
      const over = await session.ok<CreateResult>("create_animation", { player: "Player", name: "idle", length: 3, overwrite: true });
      expect(over).toMatchObject({ overwritten: true, created: false, length: 3, tracks: [] });
      await reopenClean(session, COPY);
    });

    it("copies an imported animation into an editable one with duplicate_from", async () => {
      await reopenClean(session, ROBOT);
      const before = await animationInfo(session, "Arm/AnimationPlayer", "wave");
      expect(before.read_only).toBe(true);
      // The copy goes into the default library, which is the imported one: refused.
      const err = await session.fail("create_animation", { player: "Arm/AnimationPlayer", name: "wave2", duplicate_from: "wave" });
      expect(err.code).toBe("invalid_params");
      expect(err.message).toContain("read-only");
      const copy = await session.ok<CreateResult>("create_animation", { player: "Arm/AnimationPlayer", name: "mine/wave", duplicate_from: "wave" });
      expect(copy).toMatchObject({ name: "mine/wave", library_created: true, tracks: [{ type: "rotation_3d", path: "Skeleton3D:Mid" }] });
      const info = await animationInfo(session, "Arm/AnimationPlayer", "mine/wave");
      expect(info.read_only).toBe(false);
      expect(info.tracks[0]?.keys_total).toBe(before.tracks[0]?.keys_total);
      await reopenClean(session, ROBOT);
    });

    it("refuses bad input without changing anything", async () => {
      await reopenClean(session, COPY);
      await rejected(session, "create_animation", { player: "Nope", name: "x" }, "not_found");
      await rejected(session, "create_animation", { player: "Box", name: "x" }, "invalid_params");
      await rejected(session, "create_animation", { player: "Player", name: "a:b" }, "invalid_params");
      await rejected(session, "create_animation", { player: "Player", name: "x", length: 0 }, "invalid_params");
      await rejected(session, "create_animation", { player: "Player", name: "x", loop_mode: "forever" }, "invalid_params");
      await rejected(session, "create_animation", { player: "Player", name: "x", duplicate_from: "nope" }, "not_found");
      await rejected(session, "create_animation", { player: "Player", name: "x", tracks: [{ node: "Dot", property: "nope" }] }, "not_found");
      // A key after the end is refused unless extend.
      const late = await rejected(session, "create_animation", { player: "Player", name: "x", length: 1, tracks: [{ node: "Dot", property: "position", keys: [{ time: 2, value: [0, 0] }] }] }, "invalid_params");
      expect(late.hint).toContain("extend");
      // Two tracks for the same property in one call are refused.
      await rejected(session, "create_animation", { player: "Player", name: "x", tracks: [{ node: "Dot", property: "position" }, { node: "Dot", property: "position" }] }, "already_exists");
      const extended = await session.ok<CreateResult>("create_animation", { player: "Player", name: "x", length: 1, extend: true, tracks: [{ node: "Dot", property: "position", keys: [{ time: 2, value: [0, 0] }] }] });
      expect(extended.length).toBe(2);
      await reopenClean(session, COPY);
    });
  });

  describe("add_animation_track", () => {
    it("adds a track with keys parsed for the property, paths relative to the player's root", async () => {
      await editCycle<TrackResult>(session, {
        scene: TRACKS,
        call: () =>
          session.ok<TrackResult>("add_animation_track", {
            player: "Player",
            animation: "move",
            node: "Tint",
            property: "size",
            keys: [{ time: 0, value: [10, 10] }, { time: 0.5, value: "Vector2(20, 5)" }],
            interpolation: "cubic",
            update_mode: "discrete",
            index: 0,
          }),
        live: async (result) => {
          expect(result.track).toMatchObject({ index: 0, type: "value", path: "Tint:size" });
          expect(result.track.keys.map((k) => k.value)).toEqual(["Vector2(10, 10)", "Vector2(20, 5)"]);
          const info = await animationInfo(session, "Player", "move");
          expect(info.tracks[0]).toMatchObject({ path: "Tint:size", interpolation: "cubic", update_mode: "discrete" });
          expect(info.tracks.map((t) => t.path)).toEqual(["Tint:size", "Box", "Tint:color"]);
        },
        restart: false,
      });
    });

    it("refuses a second track for the same path and type with a hint, unless allow_duplicate", async () => {
      await reopenClean(session, TRACKS);
      const err = await rejected(session, "add_animation_track", { player: "Player", animation: "move", node: "Tint", property: "color" }, "already_exists");
      expect(err.hint).toContain("set_animation_keyframe");
      const dup = await session.ok<TrackResult>("add_animation_track", { player: "Player", animation: "move", node: "Tint", property: "color", allow_duplicate: true });
      expect(dup.track.index).toBe((await animationInfo(session, "Player", "move")).tracks.length - 1);
      await reopenClean(session, TRACKS);
    });

    it("checks the node, the property and the track type", async () => {
      const base = { player: "Player", animation: "move" };
      await rejected(session, "add_animation_track", { ...base, node: "Nope", property: "position" }, "not_found");
      const typo = await rejected(session, "add_animation_track", { ...base, node: "Dot", property: "positon" }, "not_found");
      expect(JSON.stringify(typo)).toContain("position");
      await rejected(session, "add_animation_track", { ...base, type: "position_3d", node: "Dot" }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, type: "bezier", node: "Tint", property: "color" }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, type: "blend_shape", node: "Face", property: "Frown" }, "not_found");
      await rejected(session, "add_animation_track", { ...base, type: "scale_3d", node: "Skeleton", property: "Elbow" }, "not_found");
      await rejected(session, "add_animation_track", { ...base, type: "audio", node: "Dot" }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, type: "animation", node: "Dot" }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, type: "method", node: "Receiver", keys: [{ time: 0, method: "nope" }] }, "not_found");
      await rejected(session, "add_animation_track", { ...base, node: "Tint", property: "scale", keys: [{ time: 0, value: "big" }] }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, node: "Tint", property: "scale", interpolation: "smooth" }, "invalid_params");
      await rejected(session, "add_animation_track", { ...base, type: "method", node: "Receiver", update_mode: "discrete" }, "invalid_params");
    });
  });

  describe("set_animation_keyframe", () => {
    it("inserts out of order, replaces at the same time and keeps one undo step per call", async () => {
      await editCycle<KeyResult & EditFields>(session, {
        scene: KEYS,
        call: () =>
          session.ok<KeyResult & EditFields>("set_animation_keyframe", {
            player: "Player",
            animation: "idle",
            track: 0,
            keys: [{ time: 0.75, value: [1, 1] }, { time: 0.25, value: [2, 2] }, { time: 0.5, value: [3, 3] }],
          }),
        live: async (result) => {
          expect(result).toMatchObject({ track: { index: 0, path: "Dot:position", keys: 5 }, track_created: false, inserted: 2, replaced: 1, removed: 0, keys_total: 5, length: 1 });
          const keys = await trackKeys(session, "Player", "idle", 0);
          expect(keys.map((k) => [k.time, k.value])).toEqual([
            [0, "Vector2(0, 0)"],
            [0.25, "Vector2(2, 2)"],
            [0.5, "Vector2(3, 3)"],
            [0.75, "Vector2(1, 1)"],
            [1, "Vector2(0, 0)"],
          ]);
        },
        allowedErrors: ANIMATION_ALLOWED_ERRORS,
      });
    });

    it("stores times as 32-bit floats and reads 0.1 back as 0.1; replaces within half a step", async () => {
      await reopenClean(session, KEYS);
      await session.ok("set_animation_keyframe", { player: "Player", animation: "move", track: { node: "Dot", property: "modulate" }, keys: [{ time: 0.1, value: "red" }], step: 0.1 });
      const info = await animationInfo(session, "Player", "move");
      const track = info.tracks.findIndex((t) => t.path === "Dot:modulate");
      expect(track).toBeGreaterThanOrEqual(0);
      expect(info.tracks[track]?.keys?.[0]?.time).toBe(0.1);
      const near = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "move", track, keys: [{ time: 0.12, value: "blue" }] });
      expect(near).toMatchObject({ inserted: 0, replaced: 1, keys_total: 1 });
      const keys = await trackKeys(session, "Player", "move", track);
      expect(keys).toEqual([expect.objectContaining({ time: 0.12, value: "Color(0, 0, 1, 1)" })]);
      await reopenClean(session, KEYS);
    });

    it("creates a missing track addressed by node and property, unless create_track is false", async () => {
      await rejected(session, "set_animation_keyframe", { player: "Player", animation: "idle", track: { node: "Tint", property: "color" }, keys: [{ time: 0, value: "red" }], create_track: false }, "not_found");
      await editCycle<KeyResult & EditFields>(session, {
        scene: KEYS,
        call: () => session.ok<KeyResult & EditFields>("set_animation_keyframe", { player: "Player", animation: "idle", track: { node: "Tint", property: "color" }, keys: [{ time: 0, value: "red" }] }),
        live: (result) => {
          expect(result).toMatchObject({ track: { index: 1, path: "Tint:color" }, track_created: true, inserted: 1, keys_total: 1 });
        },
        restart: false,
      });
      await reopenClean(session, KEYS);
    });

    it("removes keys by time, clears a track and changes the animation's settings in the same call", async () => {
      const total = (await trackKeys(session, "Player", "idle", 0)).length;
      const removed = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "idle", track: 0, remove_times: [0.5], length: 2, loop_mode: "none" });
      expect(removed).toMatchObject({ removed: 1, keys_total: total - 1, length: 2 });
      const info = await animationInfo(session, "Player", "idle");
      expect(info).toMatchObject({ length: 2, loop_mode: "none" });
      const cleared = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "idle", track: 0, clear: true });
      expect(cleared).toMatchObject({ removed: total - 1, keys_total: 0 });
      await reopenClean(session, KEYS);
    });

    it("refuses keys after the end unless extend, and bad tracks", async () => {
      const late = await rejected(session, "set_animation_keyframe", { player: "Player", animation: "idle", track: 0, keys: [{ time: 3, value: [0, 0] }] }, "invalid_params");
      expect(late.message).toMatch(/length 1(\.0)? s/);
      await rejected(session, "set_animation_keyframe", { player: "Player", animation: "idle", track: 9, keys: [{ time: 0, value: [0, 0] }] }, "not_found");
      await rejected(session, "set_animation_keyframe", { player: "Player", animation: "idle", track: 0, keys: [{ time: 0, value: [0, 0] }], clear: true }, "invalid_params");
      await rejected(session, "set_animation_keyframe", { player: "Player", animation: "nope", track: 0, keys: [] }, "not_found");
      const extended = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "idle", track: 0, keys: [{ time: 3, value: [0, 0] }], extend: true });
      expect(extended.length).toBe(3);
      await reopenClean(session, KEYS);
    });

    it("edits an animation saved in its own file in the global history and saves the file both ways", async () => {
      await session.ok("open_scene", { path: KEYS });
      expect((await dump(session)).unsaved).toBe(false);
      const history = await globalHistory(session);
      const result = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "flash", track: 0, keys: [{ time: 0.5, value: "green" }] });
      expect(result).toMatchObject({ resource: FLASH, saved: true, inserted: 1 });
      expect(fileText(session, FLASH)).toContain("Color(0, 1, 0, 1)");
      const after = await globalHistory(session);
      expect(after.history_count).toBe(history.history_count + 1);
      const d = await dump(session);
      expect(d.unsaved).toBe(false);
      await session.ok("internal.undo", { history: "global" });
      expect(fileText(session, FLASH)).not.toContain("Color(0, 1, 0, 1)");
      await session.ok("internal.redo", { history: "global" });
      expect(fileText(session, FLASH)).toContain("Color(0, 1, 0, 1)");
      // A library file too.
      const lib = await session.ok<KeyResult>("set_animation_keyframe", { player: "Player", animation: "shared/bounce", track: 0, keys: [{ time: 0.25, value: -40 }] });
      expect(lib).toMatchObject({ resource: SHARED_LIB, saved: true });
      expect(fileText(session, SHARED_LIB)).toContain("-40");
      await session.ok("internal.undo", { history: "global" });
      expect(fileText(session, SHARED_LIB)).not.toContain("-40");
      await session.ok("internal.undo", { history: "global" });
    });
  });

  describe("get_animation_info", () => {
    it("reads tracks, keys, values at a time and problems", async () => {
      await reopenClean(session, STAGE);
      const info = await animationInfo(session, "Player", "move", { at: 1 });
      expect(info).toMatchObject({ player: "Player", library: "", name: "move", length: 2, loop_mode: "none", read_only: false, problems: [] });
      expect(info.tracks.map((t) => [t.type, t.path, t.keys_total])).toEqual([
        ["position_3d", "Box", 2],
        ["value", "Tint:color", 2],
      ]);
      expect(close(nums(info.tracks[0]?.value_at), [2, 0, 0])).toBe(true);
      expect(close(nums(info.tracks[1]?.value_at), [0.5, 0.5, 1, 1])).toBe(true);
      const filtered = await animationInfo(session, "Player", "move", { tracks: { node: "Tint" }, include_keys: false });
      expect(filtered.tracks.map((t) => t.path)).toEqual(["Tint:color"]);
      expect(filtered.tracks[0]?.keys).toBeUndefined();
      const limited = await animationInfo(session, "Player", "idle", { limit: 1 });
      expect(limited.tracks[0]).toMatchObject({ keys_total: 3 });
      expect(limited.tracks[0]?.keys).toHaveLength(1);
      const file = await animationInfo(session, "Player", "flash");
      expect(file.file).toBe(FLASH);
    });

    it("reads imported animations and reports them read-only with the reason", async () => {
      const info = await session.ok<AnimationInfo>("get_animation_info", { scene: ROBOT, player: "Arm/AnimationPlayer", animation: "wave" });
      expect(info.read_only).toBe(true);
      expect(info.read_only_reason).toContain("robot_arm.gltf");
      expect(info.tracks[0]).toMatchObject({ type: "rotation_3d", path: "Skeleton3D:Mid", node_exists: true, property_exists: true });
    });
  });

  describe("read-only animations", () => {
    it("refuses every edit of an imported animation with the way to make it editable", async () => {
      await reopenClean(session, ROBOT);
      const base = { player: "Arm/AnimationPlayer", animation: "wave" };
      const edits: Array<[string, Record<string, unknown>]> = [
        ["add_animation_track", { ...base, node: "Arm/Skeleton3D", type: "scale_3d", property: "Tip" }],
        ["set_animation_keyframe", { ...base, track: 0, keys: [{ time: 0.5, value: [0, 0, 10] }] }],
        ["remove_animation", { player: "Arm/AnimationPlayer", animation: "wave" }],
        ["create_animation", { player: "Arm/AnimationPlayer", name: "wave", overwrite: true }],
      ];
      for (const [method, params] of edits) {
        const err = await rejected(session, method, params, "invalid_params");
        expect(err.message, method).toContain("read-only");
        expect(err.hint, method).toMatch(/duplicate_from|Make Unique|Advanced Import Settings|another library/);
      }
    });
  });

  describe("remove_animation", () => {
    it("removes an animation, clearing autoplay and reporting references", async () => {
      await reopenClean(session, REMOVE);
      await session.ok("update_property", { path: "Player", property: "autoplay", value: "idle" });
      await session.ok("save_scene");
      await editCycle<RemoveResult>(session, {
        scene: REMOVE,
        call: () => session.ok<RemoveResult>("remove_animation", { player: "Player", animation: "idle" }),
        live: (result, after) => {
          expect(result).toMatchObject({ removed: { animation: "idle" }, was_autoplay: true });
          expect(node(after, "Player").properties.autoplay).toBe("");
        },
        disk: (text) => expect(nodeBlock(text, "Player", ".")).not.toContain("autoplay"),
        restart: false,
      });
    });

    it("removes one track", async () => {
      await reopenClean(session, REMOVE);
      await editCycle<RemoveResult>(session, {
        scene: REMOVE,
        call: () => session.ok<RemoveResult>("remove_animation", { player: "Player", animation: "move", track: 1 }),
        live: async (result) => {
          expect(result.removed).toMatchObject({ animation: "move", track: { index: 1, path: "Tint:color" } });
          const info = await animationInfo(session, "Player", "move");
          expect(info.tracks.map((t) => t.path)).toEqual(["Box"]);
        },
        restart: false,
      });
    });

    it("removes a library only with confirm, and reports animation tracks that used it", async () => {
      await reopenClean(session, REMOVE);
      const err = await rejected(session, "remove_animation", { player: "Player", library: "shared" }, "invalid_params");
      expect(err.message).toContain("shared/bounce");
      await session.ok("add_animation_track", { player: "Other", animation: "spin", type: "animation", node: "Player", keys: [{ time: 0, animation: "shared/bounce" }] });
      const removed = await session.ok<RemoveResult>("remove_animation", { player: "Player", library: "shared", confirm: true });
      expect(removed.removed).toMatchObject({ library: "shared" });
      expect(removed.referenced_by).toEqual([{ kind: "animation_track", player: "Other", animation: "spin", track: 1 }]);
      const list = await session.ok<ListResult>("list_animations", { path: "Player" });
      expect(list.players[0]?.libraries.map((l) => l.name)).toEqual([""]);
      await reopenClean(session, REMOVE);
      await rejected(session, "remove_animation", { player: "Player" }, "invalid_params");
      await rejected(session, "remove_animation", { player: "Player", animation: "nope" }, "not_found");
      await rejected(session, "remove_animation", { player: "Player", animation: "move", track: 7 }, "not_found");
    });
  });

  describe("track paths and node renames (question 2)", () => {
    it("rename_node and move_node rewrite the built-in tracks in the same undo step", async () => {
      await reopenClean(session, RENAME);
      const renamed = await session.ok<{ updated_references: Array<{ node: string; property: string }>; stale_references: Array<{ property: string; reason: string }> }>(
        "rename_node",
        { path: "Dot", name: "Spot" },
      );
      expect(renamed.updated_references).toEqual([{ node: "Player", property: "animation idle, track 0" }]);
      // The library saved in its own file is not rewritten: reported as stale.
      expect(renamed.stale_references).toEqual([expect.objectContaining({ property: "animation shared/bounce, track 0" })]);
      expect((await animationInfo(session, "Player", "idle")).tracks[0]?.path).toBe("Spot:position");
      const stale = await animationInfo(session, "Player", "shared/bounce");
      expect(stale.problems).toEqual([expect.objectContaining({ path: "Dot:position:y", problem: "no node at Dot" })]);
      await session.ok("move_node", { path: "Tint", parent: "Spot" });
      const move = await animationInfo(session, "Player", "move");
      expect(move.tracks.map((t) => t.path)).toEqual(["Box", "Spot/Tint:color"]);
      // An animation saved in its own file is rewritten too, and saved with the scene (as the editor does).
      expect((await animationInfo(session, "Player", "flash")).tracks[0]?.path).toBe("Spot/Tint:color");
      await session.ok("internal.undo");
      expect((await animationInfo(session, "Player", "move")).tracks[1]?.path).toBe("Tint:color");
      await session.ok("internal.undo");
      expect((await animationInfo(session, "Player", "idle")).tracks[0]?.path).toBe("Dot:position");
      await session.ok("save_scene");
      expect(sceneText(session, RENAME)).toContain('NodePath("Dot:position")');
      expect(fileText(session, SHARED_LIB)).toContain('NodePath("Dot:position:y")');
    });
  });
});
