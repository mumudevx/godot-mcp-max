import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";

interface Setting {
  value: unknown;
  type: string;
  default?: unknown;
  changed: boolean;
}

interface SettingsResult {
  settings: Record<string, Setting>;
  total: number;
  truncated: boolean;
  missing?: string[];
}

/** Everything the fixture's project.godot sets, as get_project_settings reports it. */
const FIXTURE_SETTINGS: Record<string, Setting> = {
  "application/config/description": { value: "Fixture project for godot-mcp-max tests.", type: "String", default: "", changed: true },
  "application/config/features": { value: ["4.7", "Forward Plus"], type: "PackedStringArray", default: [], changed: true },
  "application/config/name": { value: "MCP Max Fixture", type: "String", default: "", changed: true },
  "application/config/version": { value: "1.2.3", type: "String", default: "", changed: true },
  "application/run/main_scene": { value: "uid://b8mcpmaxmain1", type: "String", default: "", changed: true },
  "autoload/Game": { value: "*res://game.gd", type: "String", changed: true },
  "autoload/Settings": { value: "res://settings.gd", type: "String", changed: true },
  "display/window/size/viewport_height": { value: 720, type: "int", default: 648, changed: true },
  "display/window/size/viewport_width": { value: 1280, type: "int", default: 1152, changed: true },
  "display/window/stretch/aspect": { value: "expand", type: "String", default: "keep", changed: true },
  "display/window/stretch/mode": { value: "canvas_items", type: "String", default: "disabled", changed: true },
  "editor_plugins/enabled": { value: ["res://addons/godot_mcp_max/plugin.cfg"], type: "PackedStringArray", changed: true },
  "fixture/custom/answer": { value: 42, type: "int", changed: true },
  "rendering/environment/defaults/default_clear_color": {
    value: "Color(0.1, 0.2, 0.3, 1)",
    type: "Color",
    default: "Color(0.3, 0.3, 0.3, 1)",
    changed: true,
  },
  // Stored in project.godot, so changed even though it equals the default.
  "rendering/renderer/rendering_method": { value: "forward_plus", type: "String", default: "forward_plus", changed: true },
};

const pick = (names: string[]): Record<string, Setting> => Object.fromEntries(names.map((n) => [n, FIXTURE_SETTINGS[n] as Setting]));

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

const settings = (params: Record<string, unknown> = {}): Promise<SettingsResult> => session.ok<SettingsResult>("get_project_settings", params);

describe("get_project_settings", () => {
  it("with no arguments returns exactly what the project sets, sorted by name", async () => {
    const result = await settings();
    expect(result).toEqual({ settings: FIXTURE_SETTINGS, total: 15, truncated: false });
    expect(Object.keys(result.settings)).toEqual(Object.keys(FIXTURE_SETTINGS).sort());
  });

  it("prefix limits to a section, on whole path segments, with or without a trailing slash", async () => {
    const window = pick([
      "display/window/size/viewport_height",
      "display/window/size/viewport_width",
      "display/window/stretch/aspect",
      "display/window/stretch/mode",
    ]);
    expect(await settings({ prefix: "display/window" })).toEqual({ settings: window, total: 4, truncated: false });
    expect(await settings({ prefix: "display/window/" })).toEqual({ settings: window, total: 4, truncated: false });
    expect(await settings({ prefix: "display/win" })).toEqual({ settings: {}, total: 0, truncated: false });
    expect(await settings({ prefix: "application/config/name" })).toEqual({ settings: pick(["application/config/name"]), total: 1, truncated: false });
    expect(await settings({ prefix: "no_such_section" })).toEqual({ settings: {}, total: 0, truncated: false });
  });

  it("changed_only false adds settings left at their engine defaults", async () => {
    const result = await settings({ prefix: "display/window/size", changed_only: false });
    expect(result.settings["display/window/size/viewport_width"]).toEqual(FIXTURE_SETTINGS["display/window/size/viewport_width"]);
    expect(result.settings["display/window/size/resizable"]).toEqual({ value: true, type: "bool", default: true, changed: false });
    expect(result.settings["display/window/size/initial_position"]).toEqual({
      value: "Vector2i(0, 0)",
      type: "Vector2i",
      default: "Vector2i(0, 0)",
      changed: false,
    });
    const names = Object.keys(result.settings);
    expect(names).toEqual([...names].sort());
    expect(names.every((n) => n.startsWith("display/window/size/"))).toBe(true);
    expect(result.total).toBe(names.length);
    expect(result.truncated).toBe(false);
    for (const [name, s] of Object.entries(result.settings)) {
      if (name in FIXTURE_SETTINGS) continue;
      expect(s.changed, name).toBe(false);
      expect(s.value, name).toEqual(s.default);
    }
  });

  it("keys returns the named settings even when unchanged, and lists unknown names in missing", async () => {
    const result = await settings({ keys: ["application/config/name", "nope/x", "display/window/size/resizable", "nope/x"] });
    expect(result).toEqual({
      settings: {
        "application/config/name": FIXTURE_SETTINGS["application/config/name"],
        "display/window/size/resizable": { value: true, type: "bool", default: true, changed: false },
      },
      total: 2,
      truncated: false,
      missing: ["nope/x"],
    });
    expect(await settings({ keys: ["only/missing"] })).toEqual({ settings: {}, total: 0, truncated: false, missing: ["only/missing"] });
  });

  it("keys and prefix together return both", async () => {
    const result = await settings({ prefix: "autoload", keys: ["fixture/custom/answer"] });
    expect(result).toEqual({ settings: pick(["autoload/Game", "autoload/Settings", "fixture/custom/answer"]), total: 3, truncated: false });
  });

  it("limit cuts the sorted list and reports the total", async () => {
    expect(await settings({ limit: 1 })).toEqual({ settings: pick(["application/config/description"]), total: 15, truncated: true });
    const names = Object.keys(FIXTURE_SETTINGS).sort();
    expect(await settings({ limit: 14 })).toEqual({ settings: pick(names.slice(0, 14)), total: 15, truncated: true });
    expect(await settings({ limit: 15 })).toEqual({ settings: FIXTURE_SETTINGS, total: 15, truncated: false });
    expect(await settings({ limit: 16 })).toEqual({ settings: FIXTURE_SETTINGS, total: 15, truncated: false });
    const wide = await settings({ changed_only: false, limit: 2000 });
    expect(wide.total).toBeGreaterThan(300);
    expect(Object.keys(wide.settings)).toHaveLength(Math.min(wide.total, 2000));
    const capped = await settings({ changed_only: false });
    expect(Object.keys(capped.settings)).toHaveLength(300);
    expect(capped.truncated).toBe(true);
    expect(capped.total).toBe(wide.total);
  });

  it("validates every parameter", async () => {
    for (const params of [
      { limit: 0 },
      { limit: 2001 },
      { limit: "5" },
      { prefix: 3 },
      { keys: "application/config/name" },
      { keys: [1] },
      { changed_only: "yes" },
    ]) {
      expect((await session.fail("get_project_settings", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });
});
