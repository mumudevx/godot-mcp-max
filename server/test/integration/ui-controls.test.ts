// setup_control (layout presets against a known parent size, container
// children, focus neighbours, container settings) and add_virtual_joystick
// in the editor, and the joystick in a running (headless) game: a mouse drag
// presses the mapped actions with the expected strength and releases them.
import fs from "node:fs";
import path from "node:path";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { refusedUnchanged } from "../helpers/resource-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { nums, until } from "../helpers/systems-tools.js";
import { HUD, LEVEL, STICK, THEME, addTilemapFixture, addUiFixture } from "../helpers/twod-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { itSince } from "../helpers/version-gate.js";

interface ControlResult {
  scene: string | null;
  unsaved: boolean;
  undo_action: string | null;
  path: string;
  class: string;
  changes: Array<{ property: string; old_value: unknown; value: unknown }>;
  rect: { position: string; size: string; global_position: string };
  anchors: Record<string, number>;
  offsets: Record<string, number>;
  warnings: string[];
  focus?: { mode: string; neighbors: Record<string, unknown>; next: unknown; previous: unknown };
}

interface JoystickResult {
  scene: string | null;
  unsaved: boolean;
  undo_action: string | null;
  path: string;
  class: string;
  implementation: string;
  mode: string;
  created_files: string[];
  actions: Record<string, string>;
  rect: { position: string; size: string; global_position: string };
  center: string;
  radius: number;
  warnings: string[];
  script?: string;
  canvas_layer?: string;
}

/** Expected rectangle [x, y, w, h] of a 40 x 20 child in a 400 x 300 parent per preset (keep_size, no margin). */
const PRESET_RECTS: Record<string, [number, number, number, number]> = {
  top_left: [0, 0, 40, 20],
  top_right: [360, 0, 40, 20],
  bottom_left: [0, 280, 40, 20],
  bottom_right: [360, 280, 40, 20],
  center_left: [0, 140, 40, 20],
  center_top: [180, 0, 40, 20],
  center_right: [360, 140, 40, 20],
  center_bottom: [180, 280, 40, 20],
  center: [180, 140, 40, 20],
  left_wide: [0, 0, 40, 300],
  top_wide: [0, 0, 400, 20],
  right_wide: [360, 0, 40, 300],
  bottom_wide: [0, 280, 400, 20],
  vcenter_wide: [180, 0, 40, 300],
  hcenter_wide: [0, 140, 400, 20],
  full_rect: [0, 0, 400, 300],
};

describe("controls", () => {
  let session: ToolSession;
  const file = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));

  beforeAll(async () => {
    session = await startRuntimeSession({
      mutate: (dir) => {
        addUiFixture(dir);
        addTilemapFixture(dir);
      },
    });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  describe("setup_control", () => {
    it("gives every layout preset the expected rectangle in a known parent", async () => {
      await reopenClean(session, HUD);
      for (const [preset, rect] of Object.entries(PRESET_RECTS)) {
        const result = await session.ok<ControlResult>("setup_control", { path: "Box/Child", preset, resize_mode: "keep_size" });
        expect([...nums(result.rect.position), ...nums(result.rect.size)], preset).toEqual(rect);
        expect(nums(result.rect.global_position), preset).toEqual([500 + rect[0], 100 + rect[1]]);
        await session.ok("internal.undo");
        const back = node(await dump(session), "Box/Child").properties;
        expect([back.offset_left, back.offset_top, back.offset_right, back.offset_bottom], `undo of ${preset}`).toEqual([0, 0, 40, 20]);
      }
      const margin = await session.ok<ControlResult>("setup_control", { path: "Box/Child", preset: "bottom_right", resize_mode: "keep_size", margin: 10 });
      expect([...nums(margin.rect.position), ...nums(margin.rect.size)]).toEqual([350, 270, 40, 20]);
      expect(margin.anchors).toEqual({ left: 1, top: 1, right: 1, bottom: 1 });
      expect(margin.offsets).toEqual({ left: -50, top: -30, right: -10, bottom: -10 });
    });

    it("sets many things in one undo step: preset, size, min size, grow, pivot, mouse, tooltip, theme, overrides, properties", async () => {
      await reopenClean(session, HUD);
      await editCycle<ControlResult>(session, {
        scene: HUD,
        call: () =>
          session.ok("setup_control", {
            path: "Plain",
            preset: "top_right",
            margin: 8,
            resize_mode: "keep_size",
            min_size: [200, 40],
            grow: { horizontal: "begin" },
            pivot: [10, 5],
            mouse_filter: "stop",
            tooltip: "The score",
            theme: THEME,
            theme_type_variation: "HeaderLabel",
            overrides: { colors: { font_color: "#ffcc00" }, constants: { outline_size: 2 } },
            properties: { text: "Score: 10", horizontal_alignment: 2 },
          }),
        live: (r) => {
          expect(r).toMatchObject({ path: "Plain", class: "Label", undo_action: "Set up Plain", warnings: [] });
          expect(nums(r.rect.size)).toEqual([200, 40]);
          expect(nums(r.rect.position)).toEqual([1280 - 8 - 200, 8]);
          expect(r.changes.map((c) => c.property)).toEqual(
            expect.arrayContaining(["text", "theme", "theme_type_variation", "custom_minimum_size", "tooltip_text", "pivot_offset", "theme_override_colors/font_color", "theme_override_constants/outline_size", "anchors_preset", "mouse_filter"]),
          );
        },
        disk: (scene) => {
          const block = nodeBlock(scene, "Plain", ".");
          expect(block).toMatch(/anchors_preset = 1\n/);
          expect(block).toMatch(/theme_override_colors\/font_color = Color\(1, 0\.8, 0, 1\)/);
          expect(block).toMatch(/tooltip_text = "The score"/);
          expect(block).toMatch(/text = "Score: 10"/);
        },
      });
      await session.ok("save_scene");
    });

    it("skips the layout a parent container controls, with a warning; size flags, minimum size and focus apply", async () => {
      await reopenClean(session, HUD);
      const history = (await dump(session)).history;
      const skipped = await session.ok<ControlResult>("setup_control", { path: "Panel/Menu/Start", preset: "center", position: [5, 5] });
      expect(skipped.warnings).toEqual([expect.stringMatching(/inside the VBoxContainer Panel\/Menu.*preset, position were not applied/)]);
      expect(skipped).toMatchObject({ changes: [], undo_action: null });
      expect((await dump(session)).history).toEqual(history);
      await editCycle<ControlResult>(session, {
        scene: HUD,
        call: () =>
          session.ok("setup_control", {
            path: "Panel/Menu/Start",
            min_size: [0, 50],
            size_flags: { horizontal: ["shrink_center"], vertical: "fill", stretch_ratio: 2 },
            focus: { mode: "all", neighbors: { bottom: "Panel/Menu/Quit", top: "Panel/Menu/Title" }, next: "Panel/Menu/Quit", previous: "Plain" },
            size: [1, 1],
          }),
        live: async (r) => {
          expect(r.warnings).toEqual([expect.stringMatching(/size was not applied/)]);
          expect(r.focus).toEqual({ mode: "all", neighbors: { left: null, top: "Panel/Menu/Title", right: null, bottom: "Panel/Menu/Quit" }, next: "Panel/Menu/Quit", previous: "Plain" });
          expect(nums(r.rect.size)[1]).toBe(50);
          const start = node(await dump(session), "Panel/Menu/Start");
          expect(start.properties).toMatchObject({ focus_neighbor_bottom: "../Quit", focus_next: "../Quit", focus_previous: "../../../Plain", size_flags_horizontal: 4, size_flags_vertical: 1, size_flags_stretch_ratio: 2 });
        },
        restart: false,
      });
      const plain = await session.ok<ControlResult>("setup_control", { path: "Plain", size_flags: { horizontal: ["expand", "fill"] } });
      expect(plain.warnings).toEqual([expect.stringMatching(/size_flags only take effect inside a container/)]);
      await rejected(session, "setup_control", { path: "Panel/Menu/Start", focus: { neighbors: { bottom: "World" } } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Panel/Menu/Start", focus: { next: "Panel/Menu/Start" } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Panel/Menu/Start", focus: { neighbors: { bottom: "Nope" } } }, "not_found");
      await rejected(session, "setup_control", { path: "Panel/Menu/Start", size_flags: { horizontal: ["shrink_center", "shrink_end"] } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Panel/Menu/Start", size_flags: { horizontal: ["stretchy"] } }, "invalid_params");
    });

    it("sets a container's own settings by plain names", async () => {
      await reopenClean(session, HUD);
      await editCycle<ControlResult>(session, {
        scene: HUD,
        call: () => session.ok("setup_control", { path: "Panel/Menu", container: { separation: 20, alignment: "center" } }),
        live: (r) => expect(r.changes).toEqual(expect.arrayContaining([{ property: "alignment", old_value: 0, value: 1 }, { property: "theme_override_constants/separation", old_value: null, value: 20 }])),
        restart: false,
      });
      const grid = await session.ok<ControlResult>("setup_control", { path: "Grid", container: { columns: 2, h_separation: 6, v_separation: 3 } });
      expect(grid.changes.map((c) => c.property)).toEqual(["columns", "theme_override_constants/h_separation", "theme_override_constants/v_separation"]);
      const margins = await session.ok<ControlResult>("setup_control", { path: "Margins", container: { margins: { left: 4, right: 6 } } });
      expect(margins.changes.map((c) => [c.property, c.value])).toEqual([["theme_override_constants/margin_left", 4], ["theme_override_constants/margin_right", 6]]);
      const notContainer = await rejected(session, "setup_control", { path: "Plain", container: { separation: 3 } }, "invalid_params");
      expect(notContainer.message).toMatch(/not a container/);
      const wrong = await rejected(session, "setup_control", { path: "Grid", container: { alignment: "center" } }, "invalid_params");
      expect(wrong.hint).toBe("Its settings: columns, h_separation, v_separation.");
    });

    it("refuses what it cannot set; nothing changes", async () => {
      await reopenClean(session, HUD);
      await rejected(session, "setup_control", { path: "World", preset: "center" }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain" }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", colour: "red" }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", preset: "middle" }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", margin: 4 }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", anchors: { middle: 0.5 } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", mouse_filter: "eat" }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", theme: "res://ui/none.tres" }, "not_found");
      await rejected(session, "setup_control", { path: "Plain", overrides: { colors: { nope: "#fff" } } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", overrides: { colours: { font_color: "#fff" } } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", properties: { "theme:default_font_size": 3 } }, "invalid_params");
      await rejected(session, "setup_control", { path: "Plain", properties: { nope: 3 } });
      // A bad later setting undoes the earlier ones of the same call.
      await rejected(session, "setup_control", { path: "Plain", min_size: [50, 50], tooltip: "x", mouse_filter: "eat" }, "invalid_params");
    });
  });

  describe("add_virtual_joystick", () => {
    itSince("4.7", "the VirtualJoystick node")("adds the engine's VirtualJoystick under a new CanvasLayer in a 2D scene: one undo step", async () => {
      await reopenClean(session, LEVEL);
      const { result } = await editCycle<JoystickResult>(session, {
        scene: LEVEL,
        call: () => session.ok("add_virtual_joystick", { mode: "dynamic", deadzone: 0.1, size: 120, colors: { base: "#ffffff40", tip: "#ffffffc0" } }),
        live: (r) => {
          expect(r).toMatchObject({
            path: "TouchControls/VirtualJoystick", class: "VirtualJoystick", implementation: "builtin", mode: "dynamic", created_files: [],
            actions: { left: "ui_left", right: "ui_right", up: "ui_up", down: "ui_down" }, radius: 60, canvas_layer: "TouchControls",
            undo_action: "Add virtual joystick VirtualJoystick",
          });
          expect(nums(r.rect.position)).toEqual([32, 720 - 32 - 120]);
          expect(nums(r.center)).toEqual([92, 720 - 32 - 60]);
          expect(r.warnings).toEqual([expect.stringMatching(/emulate_touch_from_mouse/)]);
        },
        disk: (scene) => {
          expect(nodeBlock(scene, "TouchControls", ".")).toMatch(/type="CanvasLayer"/);
          const block = nodeBlock(scene, "VirtualJoystick", "TouchControls");
          expect(block).toMatch(/joystick_mode = 1/);
          expect(block).toMatch(/joystick_size = 120\.0/);
          expect(block).toMatch(/theme_override_styles\/normal_joystick = SubResource\(/);
        },
      });
      expect(result.scene).toBe(LEVEL);
      // A second joystick uses the CanvasLayer that is there now.
      const second = await session.ok<JoystickResult>("add_virtual_joystick", { preset: "bottom_right", name: "Aim" });
      expect(second).toMatchObject({ path: "TouchControls/Aim" });
      expect(second.canvas_layer).toBeUndefined();
      expect(nums(second.rect.position)).toEqual([1280 - 32 - 160, 720 - 32 - 160]);
      await reopenClean(session, LEVEL);
    });

    it("writes the script joystick once and reuses it; a different file there needs overwrite", async () => {
      await reopenClean(session, HUD);
      const first = await session.ok<JoystickResult>("add_virtual_joystick", { implementation: "script", parent: "Box", preset: "center", visibility: "touchscreen_only", actions: { up: "ui_up" } });
      expect(first).toMatchObject({ path: "Box/VirtualJoystick", class: "Control", implementation: "script", script: "res://ui/virtual_joystick.gd", created_files: ["res://ui/virtual_joystick.gd"], warnings: [] });
      expect(nums(first.rect.position)).toEqual([120, 70]);
      const template = fs.readFileSync(path.join(path.dirname(new URL(import.meta.url).pathname), "../../../addons/godot_mcp_max/templates/virtual_joystick.gd"), "utf8");
      expect(fs.readFileSync(file("res://ui/virtual_joystick.gd"), "utf8")).toBe(template);
      const props = node(await dump(session), "Box/VirtualJoystick").properties;
      expect(props).toMatchObject({ mode: 0, visibility: 1, base_radius: 80, deadzone: 0.2, action_up: "ui_up" });
      const again = await session.ok<JoystickResult>("add_virtual_joystick", { implementation: "script", parent: "Box" });
      expect(again).toMatchObject({ path: "Box/VirtualJoystick2", created_files: [] });
      fs.writeFileSync(file("res://ui/other.gd"), "extends Node\n");
      await session.ok("wait_for_import", {});
      const taken = await refusedUnchanged(session, "add_virtual_joystick", { implementation: "script", script_path: "res://ui/other.gd" }, ["res://ui/other.gd"], "already_exists");
      expect(taken.hint).toMatch(/overwrite: true/);
      const replaced = await session.ok<JoystickResult>("add_virtual_joystick", { implementation: "script", script_path: "res://ui/other.gd", overwrite: true });
      expect(replaced.created_files).toEqual(["res://ui/other.gd"]);
      await reopenClean(session, HUD);
    });

    it.skipIf(godotAtLeast("4.7"))("before Godot 4.7, auto picks the script joystick and builtin is refused", async () => {
      await reopenClean(session, LEVEL);
      const auto = await session.ok<JoystickResult>("add_virtual_joystick", {});
      expect(auto).toMatchObject({ path: "TouchControls/VirtualJoystick", class: "Control", implementation: "script" });
      const refused = await rejected(session, "add_virtual_joystick", { implementation: "builtin" }, "unsupported_version");
      expect(refused.data).toEqual({ needed: "4.7" });
      expect(refused.message).toMatch(/no VirtualJoystick node; it came with Godot 4\.7/);
      await reopenClean(session, LEVEL);
    });

    it("refuses actions the input map does not have and settings the implementation lacks", async () => {
      await reopenClean(session, HUD);
      const action = await rejected(session, "add_virtual_joystick", { actions: { left: "walk_left" } }, "not_found");
      expect(action.message).toMatch(/the input map has no action walk_left/);
      const builtinCode = godotAtLeast("4.7") ? "invalid_params" : "unsupported_version";
      await rejected(session, "add_virtual_joystick", { implementation: "builtin", visibility: "touchscreen_only" }, builtinCode);
      await rejected(session, "add_virtual_joystick", { implementation: "builtin", script_path: "res://ui/j.gd" }, builtinCode);
      await rejected(session, "add_virtual_joystick", { parent: "World" }, "invalid_params");
      await rejected(session, "add_virtual_joystick", { size: 5 }, "invalid_params");
      await rejected(session, "add_virtual_joystick", { size: 100, area_size: [50, 50] }, "invalid_params");
      await rejected(session, "add_virtual_joystick", { preset: "full_rect" }, "invalid_params");
      await rejected(session, "add_virtual_joystick", { textures: { base: "res://ui/none.png" } }, "not_found");
    });
  });

  describe("the joystick in a running game", () => {
    /** Drags from the joystick's centre by offset and returns what the reader script sees while held. */
    async function drag(center: number[], offset: [number, number]): Promise<{ right: number; up: number; vector: number[] }> {
      await session.ok("simulate_mouse_move", { position: center });
      await session.ok("simulate_mouse_click", { position: center, action: "press" });
      await session.ok("simulate_mouse_move", { position: [(center[0] as number) + offset[0], (center[1] as number) + offset[1]], steps: 4 });
      const read = await until("the reader to see the stick", async () => {
        const state = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "Reader", names: ["right", "up", "vector"] });
        const right = state.properties.right?.value as number;
        const up = state.properties.up?.value as number;
        return right > 0 || up > 0 ? { right, up, vector: nums(state.properties.vector?.value) } : undefined;
      });
      await session.ok("simulate_mouse_click", { position: [(center[0] as number) + offset[0], (center[1] as number) + offset[1]], action: "release" });
      await until("the actions to be released", async () => {
        const state = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "Reader", names: ["right", "up"] });
        return state.properties.right?.value === 0 && state.properties.up?.value === 0 ? true : undefined;
      });
      return read;
    }

    it("the script joystick takes a mouse drag: the actions get the strength of the offset and are released at the end", async () => {
      await reopenClean(session, STICK);
      const added = await session.ok<JoystickResult>("add_virtual_joystick", { implementation: "script", position: [100, 300], size: 160, deadzone: 0.1 });
      expect(added).toMatchObject({ path: "TouchControls/VirtualJoystick", implementation: "script" });
      expect(nums(added.center)).toEqual([180, 380]);
      await session.ok("save_scene");
      await playGame(session, STICK);
      const center = nums(added.center);
      const half = await drag(center, [40, 0]);
      expect(half.right).toBeCloseTo(0.5, 2);
      expect(half.vector[0]).toBeCloseTo(0.5, 2);
      const diagonal = await drag(center, [60, -60]);
      expect(diagonal.right).toBeCloseTo(Math.SQRT1_2, 2);
      expect(diagonal.up).toBeCloseTo(Math.SQRT1_2, 2);
      // Inside the dead zone nothing is pressed.
      await session.ok("simulate_mouse_click", { position: center, action: "press" });
      await session.ok("simulate_mouse_move", { position: [center[0] as number + 5, center[1] as number] });
      await session.ok("simulate_mouse_click", { position: [center[0] as number + 5, center[1] as number], action: "release" });
      const still = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "Reader", names: ["right"] });
      expect(still.properties.right?.value).toBe(0);
    });

    itSince("4.7", "the VirtualJoystick node")("the engine's VirtualJoystick takes the drag with touch emulation from the mouse on; the setting is reset after", async () => {
      await reopenClean(session, STICK);
      await session.ok("internal.close_scene", { scene: STICK });
      fs.copyFileSync(path.join(session.projectDir, "ui", "stick.tscn"), path.join(session.projectDir, "ui", "stick_builtin.tscn"));
      const scene = "res://ui/stick_builtin.tscn";
      await session.ok("wait_for_import", {});
      await session.ok("open_scene", { path: scene });
      await session.ok("delete_node", { path: "TouchControls" }).catch(() => undefined);
      const added = await session.ok<JoystickResult>("add_virtual_joystick", { implementation: "builtin", parent: ".", position: [600, 300], size: 200, deadzone: 0 });
      expect(added.warnings).toEqual([expect.stringMatching(/emulate_touch_from_mouse/)]);
      await session.ok("save_scene");
      await session.ok("set_project_setting", { name: "input_devices/pointing/emulate_touch_from_mouse", value: true });
      try {
        await playGame(session, scene);
        const center = nums(added.center);
        expect(center).toEqual([700, 400]);
        const read = await drag(center, [50, 0]);
        expect(read.right).toBeCloseTo(0.5, 2);
      } finally {
        await session.raw("stop_scene");
        await session.ok("set_project_setting", { name: "input_devices/pointing/emulate_touch_from_mouse", reset: true });
      }
    });
  });
});
