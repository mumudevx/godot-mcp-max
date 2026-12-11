// The theme tools: create_theme, set_theme_color, set_theme_constant,
// set_theme_font_size, set_theme_stylebox and get_theme_info, on a theme
// file (one global undo step that saves the file; open scenes show it at
// once) and as per-control overrides (one scene step).
import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import { ToolSession } from "../helpers/project-tools.js";
import { globalHistory, refusedUnchanged } from "../helpers/resource-tools.js";
import { FONT, HUD, ICON_PNG, THEME, addUiFixture } from "../helpers/twod-tools.js";

interface ThemeEdit {
  theme?: string;
  path?: string;
  changes: Array<{ type: string; name: string; old_value: unknown; value: any; property?: string; unchanged?: boolean }>;
  saved?: boolean;
  undo_action: string | null;
  used_by_open_scenes?: string[];
  variations?: Array<{ type: string; base_type: string }>;
  scene?: string | null;
  unsaved?: boolean;
}

interface ControlItems {
  path: string;
  class: string;
  theme_type_variation: string;
  types: string[];
  theme_owners: Array<{ path: string; theme: string | null }>;
  project_theme: string | null;
  items: Array<{ kind: string; name: string; value: unknown; source: string }>;
}

describe("theme tools", () => {
  let session: ToolSession;
  const file = (res: string): string => path.join(session.projectDir, res.replace("res://", ""));
  const text = (res: string): string => fs.readFileSync(file(res), "utf8");
  const item = async (control: string, kind: string, name: string, includeDefault = true): Promise<{ value: unknown; source: string } | undefined> =>
    (await session.ok<ControlItems>("get_theme_info", { path: control, kind, include_default: includeDefault })).items.find((i) => i.name === name);

  /** A theme file edit: one global step that saves the file; undo and redo save it too. */
  async function fileEdit(method: string, params: Record<string, unknown>, check: (r: ThemeEdit, fileText: string) => void | Promise<void>): Promise<ThemeEdit> {
    const before = await session.ok("get_theme_info", { theme: THEME });
    const history = await globalHistory(session);
    const sceneHistory = (await dump(session)).history;
    const result = await session.ok<ThemeEdit>(method, { theme: THEME, ...params });
    expect(result).toMatchObject({ theme: THEME, saved: true, used_by_open_scenes: [HUD] });
    expect((await globalHistory(session)).history_count, "one call is one global step").toBe(history.history_count + 1);
    expect((await globalHistory(session)).current_action).toBe(result.undo_action);
    expect((await dump(session)).history, "the scene history does not change").toEqual(sceneHistory);
    const after = text(THEME);
    await check(result, after);
    await session.ok("internal.undo", { history: "global" });
    expect(await session.ok("get_theme_info", { theme: THEME }), "undo puts the theme back as it was").toEqual(before);
    expect(text(THEME), "undo saves the file").not.toBe(after);
    await session.ok("internal.redo", { history: "global" });
    expect(text(THEME), "redo saves it again").toBe(after);
    return result;
  }

  beforeAll(async () => {
    session = await ToolSession.start((dir) => addUiFixture(dir));
    await session.ok("open_scene", { path: HUD });
  });

  afterAll(async () => {
    await session?.stop();
  });

  describe("get_theme_info", () => {
    it("lists what a theme file defines, its variations and the open controls that use it", async () => {
      const info = await session.ok<Record<string, any>>("get_theme_info", { theme: THEME });
      expect(info).toMatchObject({ theme: THEME, default_font: null, default_font_size: null, used_by: [{ scene: HUD, path: "Panel" }] });
      expect(info.types.map((t: { type: string }) => t.type)).toEqual(["Button", "HeaderLabel", "Panel"]);
      expect(info.types[0]).toMatchObject({ type: "Button", colors: { font_color: "Color(1, 0, 0, 1)" }, font_sizes: { font_size: 18 }, styleboxes: {} });
      expect(info.types[1]).toMatchObject({ type: "HeaderLabel", base_type: "Label", font_sizes: { font_size: 28 } });
      expect(info.types[2].styleboxes.panel).toMatchObject({ class: "StyleBoxFlat", bg_color: "Color(0.1, 0.2, 0.3, 1)" });
      const one = await session.ok<Record<string, any>>("get_theme_info", { theme: THEME, type: "Button", include_default: true });
      expect(one.types).toHaveLength(1);
      expect(Object.keys(one.types[0].defaults.styleboxes)).toEqual(expect.arrayContaining(["normal", "hover", "pressed", "disabled", "focus"]));
      await rejected(session, "get_theme_info", { theme: THEME, type: "Slider" }, "not_found");
      await rejected(session, "get_theme_info", { theme: "res://ui/none.tres" }, "not_found");
      await rejected(session, "get_theme_info", { theme: HUD }, "invalid_params");
      const noProject = await rejected(session, "get_theme_info", {}, "invalid_params");
      expect(noProject.hint).toMatch(/create_theme/);
    });

    it("tells where each value a control uses comes from: its override, a theme on an ancestor, or the default theme", async () => {
      const title = await session.ok<ControlItems>("get_theme_info", { path: "Panel/Menu/Title" });
      expect(title).toMatchObject({ class: "Label", theme_type_variation: "HeaderLabel", types: ["HeaderLabel", "Label", "Control"], theme_owners: [{ path: "Panel", theme: THEME }], project_theme: null });
      expect(title.items).toEqual([{ kind: "font_sizes", name: "font_size", value: 28, source: `theme ${THEME} on Panel` }]);
      expect(await item("Panel/Menu/Start", "colors", "font_color")).toEqual({ kind: "colors", name: "font_color", value: "Color(1, 0, 0, 1)", source: `theme ${THEME} on Panel` });
      expect(await item("Panel/Menu/Start", "colors", "font_hover_color")).toMatchObject({ source: "default theme" });
      expect(await item("Plain", "font_sizes", "font_size")).toEqual({ kind: "font_sizes", name: "font_size", value: 16, source: "default theme" });
      await session.ok("set_theme_font_size", { path: "Plain", name: "font_size", value: 30 });
      expect(await item("Plain", "font_sizes", "font_size")).toEqual({ kind: "font_sizes", name: "font_size", value: 30, source: "override" });
      await session.ok("internal.undo");
      await rejected(session, "get_theme_info", { path: "World" }, "invalid_params");
      await rejected(session, "get_theme_info", { path: "Plain", theme: THEME }, "invalid_params");
    });
  });

  describe("theme file edits", () => {
    it("sets a colour: one global step; the open scene shows it without reopening; a fresh editor loads it", async () => {
      await reopenClean(session, HUD);
      await fileEdit("set_theme_color", { type: "Button", name: "font_hover_color", value: "#00ff00" }, async (r, after) => {
        expect(r.changes).toEqual([{ type: "Button", name: "font_hover_color", old_value: null, value: "Color(0, 1, 0, 1)" }]);
        expect(r.undo_action).toBe("Set Button font_hover_color on theme.tres");
        expect(after).toMatch(/Button\/colors\/font_hover_color = Color\(0, 1, 0, 1\)/);
        expect(await item("Panel/Menu/Start", "colors", "font_hover_color")).toMatchObject({ value: "Color(0, 1, 0, 1)", source: `theme ${THEME} on Panel` });
      });
      await session.restart();
      await session.ok("open_scene", { path: HUD });
      expect(await item("Panel/Menu/Start", "colors", "font_hover_color")).toMatchObject({ value: "Color(0, 1, 0, 1)" });
    });

    it("sets constants and font sizes, several items at once, removes items, and declares a type variation", async () => {
      await fileEdit("set_theme_constant", { items: [{ type: "VBoxContainer", name: "separation", value: 14 }, { type: "Button", name: "outline_size", value: 2 }] }, (r, after) => {
        expect(r.changes.map((c) => [c.type, c.name, c.value])).toEqual([["VBoxContainer", "separation", 14], ["Button", "outline_size", 2]]);
        expect(r.undo_action).toBe("Set 2 theme items on theme.tres");
        expect(after).toMatch(/VBoxContainer\/constants\/separation = 14/);
      });
      await fileEdit("set_theme_font_size", { type: "Button", name: "font_size", remove: true }, (r, after) => {
        expect(r.changes).toEqual([{ type: "Button", name: "font_size", old_value: 18, value: null }]);
        expect(after).not.toMatch(/Button\/font_sizes\/font_size/);
      });
      await fileEdit("set_theme_font_size", { type: "SmallButton", base_type: "Button", name: "font_size", value: 11 }, (r, after) => {
        expect(r.variations).toEqual([{ type: "SmallButton", base_type: "Button" }]);
        expect(after).toMatch(/SmallButton\/base_type = &"Button"/);
        expect(after).toMatch(/SmallButton\/font_sizes\/font_size = 11/);
      });
      // A name only a variation (or allow_new) may add.
      await fileEdit("set_theme_constant", { type: "HeaderLabel", name: "line_spacing", value: 6 }, (r) => expect(r.changes[0]).toMatchObject({ value: 6 }));
      await fileEdit("set_theme_color", { type: "Label", name: "brand_color", value: "white", allow_new: true }, (r) => expect(r.changes[0]).toMatchObject({ value: "Color(1, 1, 1, 1)" }));
      // Setting the same value again changes nothing and adds no step.
      const history = await globalHistory(session);
      const same = await session.ok<ThemeEdit>("set_theme_color", { theme: THEME, type: "Label", name: "brand_color", value: "white", allow_new: true });
      expect(same).toMatchObject({ saved: false, undo_action: null, changes: [{ unchanged: true }] });
      expect(await globalHistory(session)).toEqual(history);
    });

    it("sets styleboxes in every form: flat, texture, line, empty, a saved file, a copy, and several states at once", async () => {
      await fileEdit(
        "set_theme_stylebox",
        {
          type: "Button",
          states: {
            normal: { type: "flat", bg_color: "#202020", border_width: { bottom: 3 }, border_color: "#ffffff", corner_radius: [1, 2, 3, 4], content_margin: 6, shadow_size: 2, shadow_offset: [1, 2], skew: [0.1, 0], draw_center: true, anti_aliasing: false },
            hover: { copy_from: { name: "normal" }, bg_color: "#303030" },
            pressed: { type: "line", color: "#ff0000", thickness: 3, vertical: true, grow_begin: 2 },
            focus: { type: "empty", content_margin: { left: 4 } },
            disabled: { type: "texture", texture: ICON_PNG, texture_margin: 2, region: [0, 0, 4, 4], axis_stretch: { horizontal: "tile" }, modulate: "#808080" },
          },
        },
        (r, after) => {
          const by = Object.fromEntries(r.changes.map((c) => [c.name, c.value]));
          expect(by.normal).toMatchObject({
            class: "StyleBoxFlat", bg_color: "Color(0.1254902, 0.1254902, 0.1254902, 1)", border_width_bottom: 3, border_width_top: 0,
            corner_radius_top_left: 1, corner_radius_top_right: 2, corner_radius_bottom_right: 3, corner_radius_bottom_left: 4,
            content_margin_left: 6, content_margin_bottom: 6, shadow_size: 2, shadow_offset: "Vector2(1, 2)", anti_aliasing: false,
          });
          expect(by.hover).toMatchObject({ class: "StyleBoxFlat", bg_color: "Color(0.1882353, 0.1882353, 0.1882353, 1)", border_width_bottom: 3, corner_radius_bottom_left: 4 });
          expect(by.pressed).toMatchObject({ class: "StyleBoxLine", color: "Color(1, 0, 0, 1)", thickness: 3, vertical: true, grow_begin: 2 });
          expect(by.focus).toMatchObject({ class: "StyleBoxEmpty", content_margin_left: 4, content_margin_top: -1 });
          expect(by.disabled).toMatchObject({ class: "StyleBoxTexture", texture_margin_left: 2, axis_stretch_horizontal: 1, modulate_color: "Color(0.5019608, 0.5019608, 0.5019608, 1)" });
          expect(after).toMatch(/Button\/styles\/hover = SubResource\(/);
          expect(after).toMatch(/\[sub_resource type="StyleBoxLine"/);
        },
      );
      fs.writeFileSync(file("res://ui/box.tres"), '[gd_resource type="StyleBoxFlat" format=3]\n\n[resource]\nbg_color = Color(0, 0.5, 0, 1)\n');
      await session.ok("wait_for_import", {});
      await fileEdit("set_theme_stylebox", { type: "Panel", name: "panel", value: "res://ui/box.tres" }, (r, after) => {
        expect(r.changes[0]?.value).toMatchObject({ class: "StyleBoxFlat", path: "res://ui/box.tres", bg_color: "Color(0, 0.5, 0, 1)" });
        expect(after).toMatch(/Panel\/styles\/panel = ExtResource\(/);
      });
      // copy_from a default-theme stylebox.
      await fileEdit("set_theme_stylebox", { type: "LineEdit", name: "normal", value: { copy_from: { type: "LineEdit", name: "normal" }, border_width: 2 } }, (r) => {
        expect(r.changes[0]?.value).toMatchObject({ class: "StyleBoxFlat", border_width_left: 2 });
      });
    });

    it("refuses bad items, names and values; the file and the history do not change", async () => {
      const files = [THEME];
      const unknown = await refusedUnchanged(session, "set_theme_color", { theme: THEME, type: "Button", name: "nope", value: "#fff" }, files, "invalid_params");
      expect(unknown.message).toBe("Button has no color named nope in the default theme.");
      expect(unknown.hint).toMatch(/Its colors: font_color, font_disabled_color/);
      expect(unknown.data).toMatchObject({ names: expect.arrayContaining(["font_color", "icon_normal_color"]) });
      await refusedUnchanged(session, "set_theme_color", { theme: THEME, type: "Buton", name: "font_color", value: "#fff" }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_color", { theme: THEME, type: "Button", name: "font_color", value: "not a colour" }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_color", { theme: THEME, type: "Button", name: "font_color" }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_color", { theme: THEME, path: "Plain", name: "font_color", value: "#fff" }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_color", { type: "Button", name: "font_color", value: "#fff" }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_constant", { theme: THEME, type: "VBoxContainer", name: "separation", value: 1.5 }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_font_size", { theme: THEME, type: "Label", name: "font_size", value: 0 }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_font_size", { theme: THEME, type: "Button", base_type: "Label", name: "font_size", value: 10 }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { type: "round" } }, files, "invalid_params");
      const key = await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { type: "line", bg_color: "#fff" } }, files, "invalid_params");
      expect(key.hint).toMatch(/Its settings: color, thickness/);
      await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { type: "flat", corner_radius: -1 } }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { type: "texture", texture: "res://ui/none.png" } }, files, "not_found");
      await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: { copy_from: { name: "nothing" } } }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_stylebox", { theme: THEME, type: "Button", name: "normal", value: THEME }, files, "invalid_params");
      // One bad item fails the whole call.
      await refusedUnchanged(session, "set_theme_color", { theme: THEME, items: [{ type: "Button", name: "font_color", value: "#fff" }, { type: "Button", name: "nope", value: "#fff" }] }, files, "invalid_params");
      await refusedUnchanged(session, "set_theme_color", { theme: "res://ui/none.tres", type: "Button", name: "font_color", value: "#fff" }, files, "not_found");
      await refusedUnchanged(session, "set_theme_color", { theme: FONT, type: "Button", name: "font_color", value: "#fff" }, files, "invalid_params");
    });
  });

  describe("per-control overrides", () => {
    it("sets an override of every kind on a control: one scene step, saved as theme_override_* properties", async () => {
      await reopenClean(session, HUD);
      await editCycle<ThemeEdit & { scene: string | null; unsaved: boolean }>(session, {
        scene: HUD,
        call: () => session.ok("set_theme_color", { path: "Plain", items: [{ name: "font_color", value: "#ffcc00" }, { name: "font_outline_color", value: [0, 0, 0, 1] }] }),
        live: async (r) => {
          expect(r).toMatchObject({ path: "Plain", undo_action: "Set 2 theme overrides on Plain" });
          expect(r.changes[0]).toEqual({ type: "Label", name: "font_color", property: "theme_override_colors/font_color", old_value: null, value: "Color(1, 0.8, 0, 1)" });
          expect(await item("Plain", "colors", "font_color")).toMatchObject({ source: "override", value: "Color(1, 0.8, 0, 1)" });
        },
        disk: (scene) => expect(nodeBlock(scene, "Plain", ".")).toMatch(/theme_override_colors\/font_color = Color\(1, 0\.8, 0, 1\)/),
      });
      await editCycle<ThemeEdit & { scene: string | null; unsaved: boolean }>(session, {
        scene: HUD,
        call: () => session.ok("set_theme_stylebox", { path: "Panel/Menu/Start", states: { normal: { copy_from: { name: "normal" }, bg_color: "#112233" }, hover: { type: "flat", bg_color: "#445566" } } }),
        live: async (r) => {
          expect(r.changes.map((c) => c.property)).toEqual(["theme_override_styles/normal", "theme_override_styles/hover"]);
          expect(r.changes[0]?.value).toMatchObject({ class: "StyleBoxFlat", bg_color: "Color(0.06666667, 0.13333334, 0.2, 1)" });
        },
        disk: (scene) => expect(nodeBlock(scene, "Start", "Panel/Menu")).toMatch(/theme_override_styles\/hover = SubResource\(/),
        restart: false,
      });
      await editCycle<ThemeEdit & { scene: string | null; unsaved: boolean }>(session, {
        scene: HUD,
        call: () => session.ok("set_theme_constant", { path: "Grid", name: "h_separation", value: 9 }),
        disk: (scene) => expect(nodeBlock(scene, "Grid", ".")).toMatch(/theme_override_constants\/h_separation = 9/),
        restart: false,
      });
      await editCycle<ThemeEdit & { scene: string | null; unsaved: boolean }>(session, {
        scene: HUD,
        call: () => session.ok("set_theme_font_size", { path: "Panel/Menu/Title", name: "font_size", value: 40 }),
        live: async () => expect(await item("Panel/Menu/Title", "font_sizes", "font_size")).toMatchObject({ source: "override", value: 40 }),
        restart: false,
      });
      // Removing an override goes back to the theme value.
      const removed = await session.ok<ThemeEdit>("set_theme_font_size", { path: "Panel/Menu/Title", name: "font_size", remove: true });
      expect(removed.changes[0]).toMatchObject({ old_value: 40, value: null });
      expect(await item("Panel/Menu/Title", "font_sizes", "font_size")).toMatchObject({ source: `theme ${THEME} on Panel`, value: 28 });
      const unknown = await rejected(session, "set_theme_color", { path: "Plain", name: "nope", value: "#fff" }, "invalid_params");
      expect(unknown.hint).toMatch(/Its colors: font_color/);
      await rejected(session, "set_theme_color", { path: "World", name: "font_color", value: "#fff" }, "invalid_params");
      await rejected(session, "set_theme_color", { path: "Plain", name: "font_color", value: "#fff", base_type: "Label" }, "invalid_params");
      await reopenClean(session, HUD);
    });
  });

  describe("create_theme", () => {
    it("writes a theme from the dark preset with items and variations, and assigns it in one scene step", async () => {
      await reopenClean(session, HUD);
      const { result } = await editCycle<Record<string, any> & { scene: string | null; unsaved: boolean; undo_action: string | null }>(session, {
        scene: HUD,
        call: () =>
          session.ok("create_theme", {
            path: "res://ui/themes/dark.tres",
            preset: "dark",
            base_font: FONT,
            base_font_size: 15,
            variations: { TitleLabel: "Label" },
            colors: { Label: { font_shadow_color: "#000000" } },
            constants: { TitleLabel: { outline_size: 2 } },
            font_sizes: { TitleLabel: { font_size: 32 } },
            fonts: { TitleLabel: { font: FONT } },
            icons: { CheckBox: { checked: ICON_PNG } },
            styleboxes: { Button: { hover: { copy_from: { name: "normal" }, bg_color: "#ff0000" } } },
            assign_to: "Box",
          }),
        live: async (r) => {
          expect(r).toMatchObject({ path: "res://ui/themes/dark.tres", created: true, overwritten: false, assigned_to: "Box", undo_action: "Set theme of Box" });
          expect(r.uid).toMatch(/^uid:\/\//);
          expect(r.types).toEqual(expect.arrayContaining(["Button", "Panel", "PanelContainer", "LineEdit", "Label", "VBoxContainer", "MarginContainer", "TitleLabel", "CheckBox"]));
          expect(r.items).toMatchObject({ fonts: 1, icons: 1, font_sizes: 1 });
          const info = await session.ok<Record<string, any>>("get_theme_info", { theme: "res://ui/themes/dark.tres", type: "Button" });
          expect(info.default_font_size).toBe(15);
          expect(info.types[0].styleboxes.normal).toMatchObject({ class: "StyleBoxFlat", bg_color: "Color(0.16862746, 0.1882353, 0.23137255, 1)", corner_radius_top_left: 6 });
          expect(info.types[0].styleboxes.hover).toMatchObject({ bg_color: "Color(1, 0, 0, 1)", corner_radius_top_left: 6 });
          expect(await item("Box/Child", "colors", "font_color")).toBeUndefined();
        },
        disk: (scene) => expect(nodeBlock(scene, "Box", ".")).toMatch(/theme = ExtResource\(/),
      });
      expect(text("res://ui/themes/dark.tres")).toMatch(/TitleLabel\/base_type = &"Label"/);
      expect(result.project_theme).toBeUndefined();
      const exists = await refusedUnchanged(session, "create_theme", { path: "res://ui/themes/dark.tres", preset: "light" }, ["res://ui/themes/dark.tres"], "already_exists");
      expect(exists.hint).toMatch(/overwrite: true/);
      const replaced = await session.ok<Record<string, any>>("create_theme", { path: "res://ui/themes/dark.tres", preset: "light", overwrite: true });
      expect(replaced).toMatchObject({ created: true, overwritten: true });
      expect(replaced.assigned_to).toBeUndefined();
      // The open scene's control shows the replaced theme at once.
      const light = await session.ok<Record<string, any>>("get_theme_info", { theme: "res://ui/themes/dark.tres", type: "Panel" });
      expect(light.types[0].styleboxes.panel).toMatchObject({ bg_color: "Color(0.9607843, 0.9647059, 0.972549, 1)" });
      await reopenClean(session, HUD);
    });

    it("sets the project theme: the game's theme setting points at it and controls report it; the setting is restored", async () => {
      await reopenClean(session, HUD);
      const projectFile = path.join(session.projectDir, "project.godot");
      const made = await session.ok<Record<string, any>>("create_theme", { path: "res://ui/project_theme.tres", colors: { Label: { font_color: "#00ffff" } }, set_as_project_theme: true });
      expect(made.project_theme).toMatchObject({ setting: "gui/theme/custom", value: "res://ui/project_theme.tres", old_value: "", note: expect.stringMatching(/restart/) });
      expect(fs.readFileSync(projectFile, "utf8")).toMatch(/theme\/custom="res:\/\/ui\/project_theme\.tres"/);
      expect(await item("Margins/Inner", "colors", "font_color")).toMatchObject({ source: "project theme", value: "Color(0, 1, 1, 1)" });
      // A theme on an ancestor wins over the project theme.
      expect(await item("Panel/Menu/Start", "colors", "font_color")).toMatchObject({ source: `theme ${THEME} on Panel` });
      expect((await session.ok<Record<string, any>>("get_theme_info", {})).theme).toBe("res://ui/project_theme.tres");
      const used = await session.ok<Record<string, any>>("get_theme_info", { theme: "res://ui/project_theme.tres" });
      expect(used.used_by).toEqual([{ project_setting: "gui/theme/custom" }]);
      await session.ok("set_project_setting", { name: "gui/theme/custom", reset: true });
      // ProjectSettings.save writes the whole file in its own format; the setting is gone and the others stay.
      const restored = fs.readFileSync(projectFile, "utf8");
      expect(restored).not.toMatch(/theme\/custom/);
      expect(restored).toMatch(/custom\/answer=42/);
      expect(await item("Margins/Inner", "colors", "font_color")).toMatchObject({ source: "default theme" });
    });

    it("refuses bad inputs before writing anything", async () => {
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", preset: "neon" }, ["res://ui/bad.tres"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.png" }, ["res://ui/bad.png"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui" }, [], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", colors: { Button: { nope: "#fff" } } }, ["res://ui/bad.tres"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", variations: { Label: "Button" } }, ["res://ui/bad.tres"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", base_font: ICON_PNG }, ["res://ui/bad.tres"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", assign_to: "World" }, ["res://ui/bad.tres"], "invalid_params");
      await refusedUnchanged(session, "create_theme", { path: "res://ui/bad.tres", assign_to: "Nope" }, ["res://ui/bad.tres"], "not_found");
      expect(fs.existsSync(file("res://ui/bad.tres"))).toBe(false);
    });
  });
});
