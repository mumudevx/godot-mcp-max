import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { comparable, dump, editCycle, node, nodeBlock, paths, rejected, reopenClean, type SceneDump } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { SHARED_ENV, changed, startVisualSession, vis, type SceneKind, type VisualEdit } from "../helpers/visual-tools.js";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

interface LightingResult extends VisualEdit {
  parent: string;
  lights: Array<{ path: string; type: string; status: "created" | "updated"; changed: boolean }>;
  removed: string[];
  other_lights: Array<{ path: string; type: string }>;
  renderer: { method: string; name: string };
  warnings: string[];
}

interface EnvironmentResult extends VisualEdit {
  path: string;
  created: boolean;
  environment: { class: string; path?: string } | null;
  renderer: { method: string; name: string };
  warnings: string[];
  preset?: string;
}

const LIGHTING_PRESETS = ["sunny_day", "overcast", "sunset", "night", "indoor_warm", "studio_three_point"];
const ENVIRONMENT_PRESETS = ["clear_day", "sunset", "night", "overcast", "space", "indoor_neutral"];

const LIGHTS = vis("lights.tscn");
const ENV = vis("env.tscn");
const SCENES: Record<string, SceneKind> = { "lights.tscn": "world", "env.tscn": "world", "two_env.tscn": "world" };
for (const p of LIGHTING_PRESETS) SCENES[`light_${p}.tscn`] = "world";
for (const p of ENVIRONMENT_PRESETS) SCENES[`env_${p}.tscn`] = "world";

describe("setup_lighting and setup_environment", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startVisualSession(SCENES);
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("every lighting and environment preset applies as one undo step, saves, and reloads in a fresh editor as it was", async () => {
    const dumps: Record<string, SceneDump> = {};
    for (const preset of LIGHTING_PRESETS) {
      const scene = vis(`light_${preset}.tscn`);
      const { after } = await editCycle<LightingResult>(session, {
        scene,
        call: () => session.ok<LightingResult>("setup_lighting", { preset }),
        live: (result) => {
          expect(result.parent).toBe("Lighting");
          expect(result.lights.length).toBeGreaterThan(0);
          expect(result.lights.every((l) => l.status === "created" && l.path.startsWith("Lighting/"))).toBe(true);
          expect(result.renderer).toEqual({ method: "forward_plus", name: "Forward+" });
        },
        restart: false,
      });
      dumps[scene] = after;
    }
    for (const preset of ENVIRONMENT_PRESETS) {
      const scene = vis(`env_${preset}.tscn`);
      const { after } = await editCycle<EnvironmentResult>(session, {
        scene,
        call: () => session.ok<EnvironmentResult>("setup_environment", { preset }),
        live: (result, d) => {
          expect(result).toMatchObject({ path: "WorldEnvironment", created: true, preset, environment: { class: "Environment" } });
          expect(builtin(node(d, "WorldEnvironment").properties.environment).$builtin).toBe("Environment");
        },
        restart: false,
      });
      dumps[scene] = after;
    }
    await session.restart();
    for (const [scene, after] of Object.entries(dumps)) {
      await session.ok("open_scene", { path: scene });
      expect(comparable(await dump(session)), `${scene} reloads as saved`).toEqual(comparable(after));
    }
    const errors = await session.ok<{ errors: unknown[] }>("get_editor_errors");
    expect(errors.errors).toEqual([]);
  });

  it("calling a lighting preset twice gives the same scene as calling it once; replace swaps the preset's lights", async () => {
    await session.ok("open_scene", { path: LIGHTS });
    const first = await session.ok<LightingResult>("setup_lighting", { preset: "sunny_day", sun: { energy: 1.5 } });
    expect(first.lights).toEqual([{ path: "Lighting/Sun", type: "directional", status: "created", changed: true }]);
    const once = await dump(session);
    const second = await session.ok<LightingResult>("setup_lighting", { preset: "sunny_day", sun: { energy: 1.5 } });
    expect(second).toMatchObject({ lights: [{ path: "Lighting/Sun", status: "updated", changed: false }], removed: [], undo_action: null });
    expect((await dump(session)).nodes).toEqual(once.nodes);
    await editCycle<LightingResult>(session, {
      scene: LIGHTS,
      call: () => session.ok<LightingResult>("setup_lighting", { preset: "indoor_warm" }),
      live: (result, after) => {
        expect(result.removed).toEqual(["Lighting/Sun"]);
        expect(result.lights.map((l) => [l.path, l.type])).toEqual([
          ["Lighting/Lamp", "omni"],
          ["Lighting/Fill", "omni"],
        ]);
        expect(paths(after)).not.toContain("Lighting/Sun");
        expect(result.warnings.join(" ")).toContain("preview sun");
      },
      disk: (text) => {
        expect(nodeBlock(text, "Lamp", "Lighting")).toContain("OmniLight3D");
        expect(text).not.toContain('name="Sun"');
      },
      restart: false,
    });
    await reopenClean(session, LIGHTS);
  });

  it("adds custom lights and overrides, leaves other lights alone and warns about a second sun", async () => {
    await session.ok("open_scene", { path: LIGHTS });
    await session.ok("add_node", { type: "DirectionalLight3D", name: "OldSun" });
    await session.ok("add_node", { type: "OmniLight3D", name: "Torch" });
    const result = await session.ok<LightingResult>("setup_lighting", {
      preset: "studio_three_point",
      sun: { direction: [0, -1, -1], color: "#ffeecc", energy: 0.8, shadows: false },
      lights: [
        { name: "Key", energy: 6 },
        { type: "omni", name: "Glow", position: [0, 1, 0], range: 3, color: "orange" },
        { type: "spot", position: [0, 4, 0], look_at: [0, 0, 0], angle: 20 },
      ],
    });
    expect(result.lights.map((l) => l.path)).toEqual(["Lighting/Sun", "Lighting/Key", "Lighting/Fill", "Lighting/Rim", "Lighting/Glow", "Lighting/SpotLight"]);
    expect(result.other_lights).toEqual([
      { path: "OldSun", type: "DirectionalLight3D" },
      { path: "Torch", type: "OmniLight3D" },
    ]);
    expect(result.warnings.join(" ")).toContain("other DirectionalLight3D");
    expect(changed(result)).toMatchObject({ "Key.light_energy": 6, "Glow.omni_range": 3, "SpotLight.spot_angle": 20, "Sun.shadow_enabled": false });
    const d = await dump(session);
    expect(node(d, "OldSun").properties).toEqual((await dump(session)).nodes.find((n) => n.path === "OldSun")?.properties);
    // replace false adds next to the lights there instead of updating them.
    const added = await session.ok<LightingResult>("setup_lighting", { lights: [{ type: "omni", name: "Glow" }], replace: false });
    expect(added.lights).toEqual([{ path: "Lighting/Glow2", type: "omni", status: "created", changed: true }]);
    expect(added.removed).toEqual([]);
    await reopenClean(session, LIGHTS);
  });

  it("refuses bad lighting input, changing nothing", async () => {
    await session.ok("open_scene", { path: LIGHTS });
    await rejected(session, "setup_lighting", {}, "invalid_params");
    await rejected(session, "setup_lighting", { preset: "disco" }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "area" }] }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "omni", name: "A" }, { type: "spot", name: "A" }] }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "directional", range: 5 }] }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "omni", angle: 5 }] }, "invalid_params");
    await rejected(session, "setup_lighting", { sun: { name: "Moon" } }, "invalid_params");
    await rejected(session, "setup_lighting", { sun: { direction: [0, 0, 0] } }, "invalid_params");
    await rejected(session, "setup_lighting", { sun: { rotation_degrees: [0, 0, 0], direction: [0, -1, 0] } }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "omni", energy: "lots" }] }, "invalid_params");
    await rejected(session, "setup_lighting", { lights: [{ type: "omni", brightness: 2 }] });
    await rejected(session, "setup_lighting", { preset: "night", parent: "Nope" }, "not_found");
  });

  it("calling an environment preset twice gives the same scene; overrides merge into the preset and groups switch on", async () => {
    await session.ok("open_scene", { path: ENV });
    await session.ok<EnvironmentResult>("setup_environment", { preset: "clear_day" });
    const once = await dump(session);
    const again = await session.ok<EnvironmentResult>("setup_environment", { preset: "clear_day" });
    expect(again).toMatchObject({ created: false, undo_action: null });
    expect((await dump(session)).nodes).toEqual(once.nodes);
    await session.ok("save_scene");
    await editCycle<EnvironmentResult>(session, {
      scene: ENV,
      call: () =>
        session.ok<EnvironmentResult>("setup_environment", {
          preset: "sunset",
          sky: { sky_top_color: "#102040" },
          fog: { density: 0.03, color: "#ffaa88" },
          adjustments: { saturation: 1.3 },
          tonemap: { mode: "aces" },
        }),
      live: (result, after) => {
        expect(changed(result)).toMatchObject({
          "sky:sky_material:sky_top_color": "Color(0.0627451, 0.1254902, 0.2509804, 1)",
          fog_enabled: true,
          fog_density: 0.029999999329447746,
          fog_light_color: "Color(1, 0.6666667, 0.53333336, 1)",
          adjustment_enabled: true,
          adjustment_saturation: 1.2999999523162842,
          tonemap_mode: 3,
        });
        const env = builtin(node(after, "WorldEnvironment").properties.environment);
        expect(env.properties.fog_enabled).toBe(true);
      },
    });
  });

  it("switches sky types, uses an existing WorldEnvironment, saves to a file with save_as and refuses file environments", async () => {
    await session.ok("open_scene", { path: ENV });
    const color = await session.ok<EnvironmentResult>("setup_environment", { sky: { type: "color", color: "#203040", energy: 0.5 } });
    expect(changed(color)).toMatchObject({ background_mode: 1, background_color: "Color(0.1254902, 0.1882353, 0.2509804, 1)" });
    const physical = await session.ok<EnvironmentResult>("setup_environment", { sky: { type: "physical", turbidity: 20 } });
    expect(changed(physical)).toMatchObject({ background_mode: 2 });
    const d = await dump(session);
    const sky = builtin(builtin(node(d, "WorldEnvironment").properties.environment).properties.sky);
    expect(builtin(sky.properties.sky_material).$builtin).toBe("PhysicalSkyMaterial");
    const saved = await session.ok<EnvironmentResult>("setup_environment", { preset: "night", save_as: vis("made/night_env.tres") });
    expect(saved.environment).toEqual({ class: "Environment", path: vis("made/night_env.tres") });
    expect(fs.readFileSync(path.join(session.projectDir, "visual/made/night_env.tres"), "utf8")).toContain("[gd_resource type=\"Environment\"");
    const refused = await rejected(session, "setup_environment", { preset: "night" }, "invalid_params");
    expect(refused.hint).toContain("edit_resource");
    await rejected(session, "setup_environment", { preset: "night", save_as: vis("made/night_env.tres") }, "already_exists");
    await session.ok("update_property", { path: "WorldEnvironment", property: "environment", value: SHARED_ENV });
    await rejected(session, "setup_environment", { fog: { density: 0.1 } }, "invalid_params");
    await reopenClean(session, ENV);
  });

  it("refuses a scene with two WorldEnvironments unless path picks one, and bad groups", async () => {
    const scene = vis("two_env.tscn");
    await session.ok("open_scene", { path: scene });
    await session.ok("add_node", { type: "WorldEnvironment", name: "EnvA" });
    await session.ok("add_node", { type: "WorldEnvironment", name: "EnvB" });
    const two = await rejected(session, "setup_environment", { preset: "space" }, "invalid_params");
    expect(two.data).toMatchObject({ world_environments: ["EnvA", "EnvB"] });
    const picked = await session.ok<EnvironmentResult>("setup_environment", { preset: "space", path: "EnvB" });
    expect(picked).toMatchObject({ path: "EnvB", created: false });
    expect(picked.warnings.join(" ")).toContain("2 WorldEnvironment");
    await rejected(session, "setup_environment", { path: "EnvA", sky: { type: "cubemap" } }, "invalid_params");
    await rejected(session, "setup_environment", { path: "EnvA", sky: { type: "color", turbidity: 3 } }, "invalid_params");
    await rejected(session, "setup_environment", { path: "EnvA", fog: { thickness: 3 } });
    await rejected(session, "setup_environment", { path: "EnvA", fog: "thick" }, "invalid_params");
    await rejected(session, "setup_environment", { path: "EnvA" }, "invalid_params");
    await rejected(session, "setup_environment", { path: ".", preset: "space" }, "invalid_params");
    await reopenClean(session, scene);
  });

  it("names environment groups the Mobile renderer ignores", async () => {
    await session.ok("set_project_setting", { name: "rendering/renderer/rendering_method", value: "mobile" });
    try {
      await session.ok("open_scene", { path: ENV });
      const result = await session.ok<EnvironmentResult>("setup_environment", { ssao: { intensity: 2 }, sdfgi: { enabled: true }, glow: { intensity: 1 } });
      expect(result.renderer).toEqual({ method: "mobile", name: "Mobile" });
      expect(result.warnings).toHaveLength(2);
      expect(result.warnings.join(" ")).toMatch(/ssao.*Mobile/);
      expect(result.warnings.join(" ")).toMatch(/sdfgi.*Mobile/);
      await reopenClean(session, ENV);
    } finally {
      await session.ok("set_project_setting", { name: "rendering/renderer/rendering_method", value: "forward_plus" });
    }
  });
});
