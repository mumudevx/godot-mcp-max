import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { comparable, dump, editCycle, node, nodeBlock, rejected, reopenClean, type SceneDump } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { fileText, globalHistory } from "../helpers/resource-tools.js";
import { RAMP, SHARED_PROCESS, SWIRL, changed, startVisualSession, vis, type SceneKind, type VisualEdit } from "../helpers/visual-tools.js";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

interface Created extends VisualEdit {
  path: string;
  class: string;
  process_material?: { class: string; path?: string };
  draw: Array<Record<string, unknown>>;
  preset?: string;
  visibility_aabb?: string;
  visibility_rect?: string;
  warnings: string[];
}

interface MaterialEdit extends VisualEdit {
  path: string;
  written_to: "process_material" | "node";
  draw_changes: Array<{ property: string; value: unknown; unchanged?: boolean }>;
  warnings: string[];
  preset?: string;
  resource?: string;
  saved?: boolean;
}

interface Gradient extends VisualEdit {
  path: string;
  target: string;
  written_to: string;
  stops: Array<{ offset: number; color: string }>;
  replaced: boolean;
  warnings: string[];
}

interface Info {
  path: string;
  class: string;
  emitting: boolean;
  amount: number;
  lifetime: number;
  one_shot: boolean;
  explosiveness: number;
  local_coords: boolean;
  settings: Record<string, unknown> | null;
  color_ramp: Array<{ offset: number; color: string }> | null;
  color_initial_ramp: Array<{ offset: number; color: string }> | null;
  process_material: { class: string; path?: string; shader?: string } | null;
  draw: Array<Record<string, unknown>>;
  visibility_aabb?: string;
  visibility_rect?: string;
  estimated_max_particles: number;
  configuration_warnings: string[] | null;
  warnings: string[];
}

const PRESETS = ["fire", "smoke", "sparks", "explosion", "rain", "snow", "magic", "dust", "embers", "fountain"];
const CLASSES: Array<{ kind: "gpu" | "cpu"; dimension: "3d" | "2d"; cls: string; scene: string }> = [
  { kind: "gpu", dimension: "3d", cls: "GPUParticles3D", scene: vis("p_gpu3d.tscn") },
  { kind: "gpu", dimension: "2d", cls: "GPUParticles2D", scene: vis("p_gpu2d.tscn") },
  { kind: "cpu", dimension: "3d", cls: "CPUParticles3D", scene: vis("p_cpu3d.tscn") },
  { kind: "cpu", dimension: "2d", cls: "CPUParticles2D", scene: vis("p_cpu2d.tscn") },
];
const PRESETS_3D = vis("presets3d.tscn");
const PRESETS_2D = vis("presets2d.tscn");
const EDITS = vis("pedits.tscn");

const SCENES: Record<string, SceneKind> = {
  "p_gpu3d.tscn": "world",
  "p_gpu2d.tscn": "canvas",
  "p_cpu3d.tscn": "world",
  "p_cpu2d.tscn": "canvas",
  "presets3d.tscn": "world",
  "presets2d.tscn": "canvas",
  "pedits.tscn": "world",
  "pshape3d.tscn": "world",
  "pshape2d.tscn": "canvas",
  "pbounds.tscn": "world",
  "pbounds2d.tscn": "canvas",
};
const SHAPE_3D = vis("pshape3d.tscn");
const SHAPE_2D = vis("pshape2d.tscn");
const BOUNDS = vis("pbounds.tscn");
const BOUNDS_2D = vis("pbounds2d.tscn");

interface Fitted extends MaterialEdit {
  bounds_fitted: boolean;
}

const subResources = (text: string, type: string): number => text.split(`[sub_resource type="${type}"`).length - 1;

const close = (a: unknown, b: number): boolean => Math.abs(Number(a) - b) < 1e-4;

describe("particle tools", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startVisualSession(SCENES);
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("creates a visible, coloured system of each particle class as one undo step", async () => {
    for (const [i, c] of CLASSES.entries()) {
      await editCycle<Created>(session, {
        scene: c.scene,
        call: () => session.ok<Created>("create_particles", { kind: c.kind, name: "Fx", amount: 40, lifetime: 2, position: c.dimension === "3d" ? [1, 2, 3] : [100, 50] }),
        live: (result, after) => {
          expect(result).toMatchObject({ path: "Fx", class: c.cls, warnings: [] });
          const fx = node(after, "Fx");
          expect(fx.class).toBe(c.cls);
          expect(fx.properties.amount).toBe(40);
          if (c.dimension === "3d") {
            const draw = result.draw[0] ?? {};
            expect(draw).toMatchObject({ mesh: { class: "QuadMesh" }, material: { class: "StandardMaterial3D" }, billboard: true, vertex_color: true, transparency: true, unshaded: true });
          } else {
            expect(result.draw[0]).toMatchObject({ texture: { class: "GradientTexture2D" } });
          }
          if (c.kind === "gpu") {
            expect(result.process_material).toEqual({ class: "ParticleProcessMaterial" });
            expect(result[c.dimension === "3d" ? "visibility_aabb" : "visibility_rect"]).toBeTruthy();
          } else {
            expect(result.process_material).toBeUndefined();
          }
        },
        // One fresh editor for the four (the last), to keep the file quick.
        restart: i === CLASSES.length - 1,
      });
    }
  });

  it("every preset applies to every class in 3D and 2D, saves, and reloads in a fresh editor with no errors", async () => {
    const dumps: Record<string, SceneDump> = {};
    for (const [scene, dimension] of [
      [PRESETS_3D, "3d"],
      [PRESETS_2D, "2d"],
    ] as const) {
      await session.ok("open_scene", { path: scene });
      for (const preset of PRESETS) {
        const gpu = await session.ok<Created>("create_particles", { preset, name: `G_${preset}` });
        expect(gpu).toMatchObject({ preset, class: dimension === "3d" ? "GPUParticles3D" : "GPUParticles2D" });
        const cpu = await session.ok<Created>("create_particles", { kind: "cpu", name: `C_${preset}` });
        const applied = await session.ok<MaterialEdit>("apply_particle_preset", { path: cpu.path, preset });
        expect(applied).toMatchObject({ preset, written_to: "node" });
        for (const p of [gpu.path, cpu.path]) {
          const info = await session.ok<Info>("get_particle_info", { path: p });
          expect(info.configuration_warnings, `${p} ${JSON.stringify(info.configuration_warnings)}`).toEqual([]);
          expect(info.warnings, `${p}`).toEqual([]);
          expect(info.color_ramp?.length).toBeGreaterThan(1);
        }
      }
      await session.ok("save_scene");
      dumps[scene] = await dump(session);
    }
    await session.restart();
    for (const [scene, saved] of Object.entries(dumps)) {
      await session.ok("open_scene", { path: scene });
      // The editor plays one-shot systems and turns emitting off when the shot ends, at a time of its own
      // (the file keeps emitting = true: particles-one-shot.test.ts).
      const withoutShot = (d: SceneDump): unknown =>
        (comparable(d) as Array<{ path: string; properties: Record<string, unknown> }>).map((n) =>
          n.path.endsWith("_explosion") ? { ...n, properties: { ...n.properties, emitting: null } } : n,
        );
      expect(withoutShot(await dump(session))).toEqual(withoutShot(saved));
    }
    expect((await session.ok<{ errors: unknown[] }>("get_editor_errors")).errors).toEqual([]);
  });

  it("the friendly keys round-trip through get_particle_info for all four classes", async () => {
    for (const c of CLASSES) {
      await session.ok("open_scene", { path: c.scene });
      const is3d = c.dimension === "3d";
      const settings: Record<string, unknown> = {
        direction: is3d ? [0, 0, -1] : [1, 0],
        spread: 33,
        velocity: [2, 4],
        gravity: is3d ? [0, -3, 0] : [0, 50],
        emission_shape: is3d ? { shape: "box", extents: [1, 2, 3] } : { shape: "box", extents: [10, 20] },
        scale: [0.5, 1.5],
        scale_curve: [[0, 0.5], [0.5, 1], [1, 0]],
        angular_velocity: [-10, 10],
        damping: 1,
        radial_accel: [0.5, 1],
        tangential_accel: [-1, 1],
        color: "#ff8000",
        hue_variation: [-0.1, 0.1],
        lifetime_randomness: 0.25,
        ...(c.kind === "gpu" ? { turbulence: { strength: 2, scale: 3, speed: 0.5, influence: [0.1, 0.2] } } : {}),
      };
      await editCycle<MaterialEdit>(session, {
        scene: c.scene,
        call: () => session.ok<MaterialEdit>("set_particle_material", { path: "Fx", ...settings }),
        live: (result) => expect(result.written_to).toBe(c.kind === "gpu" ? "process_material" : "node"),
        restart: false,
      });
      const info = await session.ok<Info>("get_particle_info", { path: "Fx" });
      const s = info.settings ?? {};
      expect(s.direction).toEqual(settings.direction);
      expect(s.spread).toBe(33);
      expect(s.velocity).toEqual([2, 4]);
      expect(s.gravity).toEqual(settings.gravity);
      expect(s.emission_shape).toEqual(settings.emission_shape);
      expect(s.scale).toEqual([0.5, 1.5]);
      expect(s.scale_curve).toEqual([[0, 0.5], [0.5, 1], [1, 0]]);
      expect(s.angular_velocity).toEqual([-10, 10]);
      expect(s.damping).toEqual([1, 1]);
      expect(s.radial_accel).toEqual([0.5, 1]);
      expect(s.tangential_accel).toEqual([-1, 1]);
      expect(s.color).toBe("Color(1, 0.5019608, 0, 1)");
      expect((s.hue_variation as number[]).every((v, i) => close(v, [-0.1, 0.1][i] ?? 0))).toBe(true);
      expect(close(s.lifetime_randomness, 0.25)).toBe(true);
      if (c.kind === "gpu") {
        const t = s.turbulence as Record<string, unknown>;
        expect(t).toMatchObject({ enabled: true, strength: 2, scale: 3, speed: 0.5 });
        expect((t.influence as number[]).map((v) => Math.round(v * 10) / 10)).toEqual([0.1, 0.2]);
      } else {
        expect(s.turbulence).toBeUndefined();
      }
      for (const shape of [{ shape: "point" }, { shape: "sphere", radius: 2 }, { shape: "sphere", radius: 1, surface: true }, ...(is3d ? [{ shape: "ring", radius: 2, inner_radius: 1, height: 0.5, axis: [0, 0, 1] }] : [])]) {
        await session.ok("set_particle_material", { path: "Fx", emission_shape: shape });
        const read = await session.ok<Info>("get_particle_info", { path: "Fx" });
        expect(read.settings?.emission_shape).toEqual(shape);
      }
      await reopenClean(session, c.scene);
    }
  });

  it("CPU particles name the keys they do not have instead of failing", async () => {
    await session.ok("open_scene", { path: CLASSES[3]?.scene ?? "" });
    const result = await session.ok<MaterialEdit>("set_particle_material", { path: "Fx", turbulence: { strength: 1 }, flatness: 0.5, spread: 10 });
    expect(result.warnings.join(" ")).toContain("turbulence exists only for GPU particles");
    expect(result.warnings.join(" ")).toContain("flatness has no effect on CPUParticles2D");
    expect(changed(result)).toEqual({ spread: 10 });
    await reopenClean(session, CLASSES[3]?.scene ?? "");
  });

  it("sets colour ramps: evenly spread, with offsets and alpha fades, edited in place the second time", async () => {
    await session.ok("open_scene", { path: EDITS });
    await session.ok("create_particles", { name: "Fx" });
    await session.ok("create_particles", { name: "Cpu", kind: "cpu" });
    await session.ok("save_scene");
    await editCycle<Gradient>(session, {
      scene: EDITS,
      call: () => session.ok<Gradient>("set_particle_color_gradient", { path: "Fx", colors: ["yellow", "red", "black"], alpha_fade: "in_out" }),
      live: (result) => {
        expect(result).toMatchObject({ target: "over_lifetime", written_to: "process_material", replaced: true, warnings: [] });
        expect(result.stops).toEqual([
          { offset: 0, color: "Color(1, 1, 0, 0)" },
          { offset: 0.5, color: "Color(1, 0, 0, 1)" },
          { offset: 1, color: "Color(0, 0, 0, 0)" },
        ]);
        expect(Object.keys(changed(result))).toEqual(["color_ramp:gradient:offsets", "color_ramp:gradient:colors"]);
      },
      restart: false,
    });
    const initial = await session.ok<Gradient>("set_particle_color_gradient", { path: "Cpu", target: "initial", colors: [{ offset: 0.2, color: "blue" }, { offset: 0, color: "white" }] });
    expect(initial).toMatchObject({ written_to: "node", replaced: false, stops: [{ offset: 0, color: "Color(1, 1, 1, 1)" }, { offset: 0.2, color: "Color(0, 0, 1, 1)" }] });
    const fadeIn = await session.ok<Gradient>("set_particle_color_gradient", { path: "Cpu", colors: ["white", "white"], alpha_fade: "in" });
    expect(fadeIn.stops).toEqual([{ offset: 0, color: "Color(1, 1, 1, 0)" }, { offset: 1, color: "Color(1, 1, 1, 1)" }]);
    const info = await session.ok<Info>("get_particle_info", { path: "Cpu" });
    expect(info.color_initial_ramp?.map((stop) => ({ ...stop, offset: Math.round(stop.offset * 1000) / 1000 }))).toEqual(initial.stops);
    // A draw material without vertex colours does not show the ramp.
    await session.ok("update_property", { path: "Fx", property: "draw_pass_1:material:vertex_color_use_as_albedo", value: false });
    const warned = await session.ok<Gradient>("set_particle_color_gradient", { path: "Fx", colors: ["green", "blue"] });
    expect(warned.warnings.join(" ")).toContain("vertex_color_use_as_albedo");
    // A ramp saved in its own file is replaced by a built-in one, and the file is left alone.
    await session.ok("update_property", { path: "Cpu", property: "color_ramp", value: RAMP });
    const fromFile = await session.ok<Gradient>("set_particle_color_gradient", { path: "Cpu", colors: ["red", "red"] });
    expect(fromFile.warnings.join(" ")).toContain(RAMP);
    expect(fileText(session, RAMP)).toContain("colors = PackedColorArray(0, 0, 1, 1, 0, 1, 0, 1)");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: [] }, "invalid_params");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: ["notacolour"] }, "invalid_params");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: [{ offset: 0, color: "red" }, "blue"] }, "invalid_params");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: [{ offset: 2, color: "red" }] }, "invalid_params");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: ["red"], alpha_fade: "out" }, "invalid_params");
    await rejected(session, "set_particle_color_gradient", { path: "Fx", colors: ["red"], target: "final" }, "invalid_params");
    await reopenClean(session, EDITS);
  });

  it("set_particle_material changes draw settings and real properties, and puts a particles shader on", async () => {
    await session.ok("open_scene", { path: EDITS });
    await editCycle<MaterialEdit>(session, {
      scene: EDITS,
      call: () => session.ok<MaterialEdit>("set_particle_material", { path: "Fx", velocity: 5, properties: { attractor_interaction_enabled: false, amount_ratio: 0.5 }, draw: { blend: "add", size: [0.3, 0.6], billboard: false } }),
      live: (result, after) => {
        expect(changed(result)).toMatchObject({ initial_velocity: "Vector2(5, 5)", attractor_interaction_enabled: false, amount_ratio: 0.5 });
        expect(result.draw_changes.filter((c) => !c.unchanged).map((c) => c.property)).toEqual(["draw_pass_1:size", "draw_pass_1:material:blend_mode", "draw_pass_1:material:billboard_mode"]);
        expect(node(after, "Fx").properties.amount_ratio).toBe(0.5);
      },
      restart: false,
    });
    const info = await session.ok<Info>("get_particle_info", { path: "Fx" });
    expect(info.estimated_max_particles).toBe(16);
    await editCycle<MaterialEdit>(session, {
      scene: EDITS,
      call: () => session.ok<MaterialEdit>("set_particle_material", { path: "Fx", shader: SWIRL, params: { speed: 4, tint: "cyan" } }),
      live: (result, after) => {
        expect(result.warnings.join(" ")).toContain("replaced by the shader");
        const material = builtin(node(after, "Fx").properties.process_material);
        expect(material.$builtin).toBe("ShaderMaterial");
        expect(material.properties["shader_parameter/speed"]).toBe(4);
      },
      disk: (text) => expect(nodeBlock(text, "Fx", ".")).toMatch(/process_material = SubResource\("ShaderMaterial_\w+"\)/),
      restart: false,
    });
    const shaderInfo = await session.ok<Info>("get_particle_info", { path: "Fx" });
    expect(shaderInfo).toMatchObject({ settings: null, color_ramp: null, process_material: { class: "ShaderMaterial", shader: SWIRL } });
    await rejected(session, "set_particle_material", { path: "Fx", velocity: 2 }, "invalid_params");
    const back = await session.ok<MaterialEdit>("apply_particle_preset", { path: "Fx", preset: "sparks" });
    expect(back.warnings.join(" ")).toContain("replaced by a ParticleProcessMaterial");
    await rejected(session, "set_particle_material", { path: "Cpu", shader: SWIRL }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", shader: vis("tiles.tres") }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", shader: "res://visual/nope.gdshader" }, "not_found");
    await rejected(session, "set_particle_material", { path: "Fx" }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", velocity: "fast" }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", emission_shape: "cone" }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", direction: [1, 2] }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", draw: { glow: true } }, "invalid_params");
    await rejected(session, "set_particle_material", { path: "Fx", properties: { nope: 1 } });
    await rejected(session, "set_particle_material", { path: ".", velocity: 1 }, "invalid_params");
    await reopenClean(session, EDITS);
  });

  it("edits a process material saved in its own file in the global history and saves it", async () => {
    await session.ok("open_scene", { path: EDITS });
    await session.ok("update_property", { path: "Fx", property: "process_material", value: SHARED_PROCESS });
    await session.ok("save_scene");
    const before = await globalHistory(session);
    const result = await session.ok<MaterialEdit>("set_particle_material", { path: "Fx", spread: 75 });
    expect(result).toMatchObject({ resource: SHARED_PROCESS, saved: true, written_to: "process_material" });
    expect(fileText(session, SHARED_PROCESS)).toContain("spread = 75.0");
    expect((await globalHistory(session)).history_count).toBe(before.history_count + 1);
    await session.ok("internal.undo", { history: "global" });
    expect(fileText(session, SHARED_PROCESS)).toContain("spread = 30.0");
    await rejected(session, "set_particle_material", { path: "Fx", spread: 10, draw: { blend: "add" } }, "invalid_params");
    await rejected(session, "apply_particle_preset", { path: "Fx", preset: "fire" }, "invalid_params");
    await session.ok("update_property", { path: "Fx", property: "process_material", value: { $new: "ParticleProcessMaterial" } });
    await session.ok("save_scene");
  });

  it("apply_particle_preset scales and tints a preset, keeps the draw setup when asked and lists the presets for an unknown one", async () => {
    await session.ok("open_scene", { path: EDITS });
    const base = await session.ok<MaterialEdit>("apply_particle_preset", { path: "Fx", preset: "fire" });
    const baseInfo = await session.ok<Info>("get_particle_info", { path: "Fx" });
    await editCycle<MaterialEdit>(session, {
      scene: EDITS,
      call: () => session.ok<MaterialEdit>("apply_particle_preset", { path: "Fx", preset: "fire", scale: 2, color: "#8080ff" }),
      live: (result) => {
        expect(result).toMatchObject({ preset: "fire", written_to: "process_material" });
      },
      restart: false,
    });
    const scaled = await session.ok<Info>("get_particle_info", { path: "Fx" });
    expect(scaled.settings?.velocity).toEqual((baseInfo.settings?.velocity as number[]).map((v) => v * 2));
    expect(scaled.color_ramp?.[0]?.color).not.toBe(baseInfo.color_ramp?.[0]?.color);
    expect(base.preset).toBe("fire");
    await session.ok("update_property", { path: "Fx", property: "draw_pass_1", value: { $new: "SphereMesh", properties: { radius: 0.1, height: 0.2 } } });
    const kept = await session.ok<MaterialEdit>("apply_particle_preset", { path: "Fx", preset: "embers", keep_draw: true });
    expect(kept.draw_changes).toEqual([]);
    expect(kept.warnings.join(" ")).toContain("no material");
    const replaced = await session.ok<MaterialEdit>("apply_particle_preset", { path: "Fx", preset: "embers" });
    expect(replaced.draw_changes.map((c) => c.property)).toContain("draw_pass_1");
    // fire uses damping and angular_velocity, embers does not: they are reset, so the result does not depend on what was there.
    const embers = await session.ok<Info>("get_particle_info", { path: "Fx" });
    expect(embers.settings).toMatchObject({ damping: [0, 0], angular_velocity: [0, 0], scale_curve: null });
    await session.ok("apply_particle_preset", { path: "Fx", preset: "embers" });
    expect((await session.ok<Info>("get_particle_info", { path: "Fx" })).settings).toEqual(embers.settings);
    const unknown = await rejected(session, "apply_particle_preset", { path: "Fx", preset: "lava" }, "invalid_params");
    expect(unknown.data).toEqual({ presets: PRESETS });
    await rejected(session, "apply_particle_preset", { path: "Fx", preset: "fire", scale: 0 }, "invalid_params");
    await rejected(session, "apply_particle_preset", { path: "Fx", preset: "fire", color: "nope" }, "invalid_params");
    await rejected(session, "apply_particle_preset", { path: "Fx" }, "invalid_params");
    await reopenClean(session, EDITS);
  });

  it("get_particle_info reports configuration warnings of bare nodes and refuses other nodes", async () => {
    await session.ok("open_scene", { path: EDITS });
    await session.ok("add_node", { type: "GPUParticles3D", name: "Bare" });
    const info = await session.ok<Info>("get_particle_info", { path: "Bare" });
    expect(info.configuration_warnings?.length).toBeGreaterThan(0);
    expect(info.warnings.join(" ")).toContain("no process material");
    expect(info.configuration_warnings?.join(" ")).toMatch(/draw passes|process the particles/);
    await rejected(session, "get_particle_info", { path: "." }, "invalid_params");
    await rejected(session, "get_particle_info", { path: "Nope" }, "not_found");
    await rejected(session, "create_particles", { kind: "fast" }, "invalid_params");
    await rejected(session, "create_particles", { preset: "lava" }, "invalid_params");
    await rejected(session, "create_particles", { amount: "many" }, "invalid_params");
    await rejected(session, "create_particles", { texture: "res://nope.png" });
    await reopenClean(session, EDITS);
  });

  it("new systems draw a soft round texture, presets pick their shape, and a scene stores each shape once", async () => {
    await session.ok("open_scene", { path: SHAPE_3D });
    const fire = await session.ok<Created>("create_particles", { preset: "fire", name: "Fire" });
    expect(fire.draw[0]).toMatchObject({ shape: "soft", texture: { class: "GradientTexture2D" }, vertex_color: true, transparency: true });
    const plain = await session.ok<Created>("create_particles", { kind: "cpu", name: "Plain" });
    expect(plain.draw[0]).toMatchObject({ pass: "mesh", shape: "soft" });
    const sparks = await session.ok<Created>("create_particles", { preset: "sparks", name: "Sparks" });
    expect(sparks.draw[0]?.shape).toBe("glow");
    const rain = await session.ok<Created>("create_particles", { preset: "rain", name: "Rain", kind: "cpu" });
    expect(rain.draw[0]?.shape).toBe("round");
    await session.ok("save_scene");
    const text = fileText(session, SHAPE_3D);
    // Four systems, three shapes: Fire and Plain share one soft texture. Each texture is a few numbers, not pixels.
    expect(subResources(text, "GradientTexture2D")).toBe(3);
    expect(text).not.toMatch(/PackedByteArray|data = \{/);
    await reopenClean(session, SHAPE_3D);

    await session.ok("open_scene", { path: SHAPE_2D });
    const flat = await session.ok<Created>("create_particles", { name: "Flat" });
    expect(flat.draw[0]).toMatchObject({ shape: "soft", texture: { class: "GradientTexture2D" } });
    const magic = await session.ok<Created>("create_particles", { preset: "magic", name: "Magic", kind: "cpu" });
    expect(magic.draw[0]?.shape).toBe("glow");
    await session.ok("save_scene");
    await reopenClean(session, SHAPE_2D);
  });

  it("draw.shape switches the texture as one undo step and round-trips through get_particle_info for all four classes", async () => {
    await session.ok("open_scene", { path: SHAPE_3D });
    await editCycle<MaterialEdit>(session, {
      scene: SHAPE_3D,
      call: () => session.ok<MaterialEdit>("set_particle_material", { path: "Fire", draw: { shape: "round" } }),
      live: (result) => {
        expect(result.draw_changes.filter((c) => !c.unchanged).map((c) => c.property)).toEqual(["draw_pass_1:material:albedo_texture"]);
      },
      disk: (text) => expect(subResources(text, "GradientTexture2D")).toBe(3),
    });
    for (const c of CLASSES) {
      await session.ok("open_scene", { path: c.scene });
      for (const shape of ["round", "glow", "square", "soft"]) {
        await session.ok("set_particle_material", { path: "Fx", draw: { shape } });
        const info = await session.ok<Info>("get_particle_info", { path: "Fx" });
        expect(info.draw[0]?.shape, `${c.cls} ${shape}`).toBe(shape);
      }
    }
    await session.ok("open_scene", { path: CLASSES[0]?.scene as string });
    await editCycle<MaterialEdit>(session, {
      scene: CLASSES[0]?.scene as string,
      call: () => session.ok<MaterialEdit>("set_particle_material", { path: "Fx", draw: { shape: "square" } }),
      live: (_result, after) => {
        const quad = builtin(node(after, "Fx").properties.draw_pass_1);
        expect(builtin(quad.properties.material).properties.albedo_texture ?? null).toBeNull();
      },
      restart: false,
    });
    const shape = await rejected(session, "set_particle_material", { path: "Fx", draw: { shape: "star" } }, "invalid_params");
    expect(shape.data).toMatchObject({ allowed: ["soft", "glow", "round", "square"] });
    await rejected(session, "set_particle_material", { path: "Fx", draw: { shape: "soft", texture: "res://icon.svg" } }, "invalid_params");
    for (const c of CLASSES) await reopenClean(session, c.scene);
  });

  it("set_particle_material grows the visibility bounds in the same undo step, unless fit_bounds is false", async () => {
    await session.ok("open_scene", { path: BOUNDS });
    await session.ok("create_particles", { name: "Fx" });
    await session.ok("save_scene");
    let grown = "";
    await editCycle<Fitted>(session, {
      scene: BOUNDS,
      call: () => session.ok<Fitted>("set_particle_material", { path: "Fx", velocity: [8, 10] }),
      live: (result, after) => {
        expect(result.bounds_fitted).toBe(true);
        expect(result.warnings.join(" ")).not.toContain("beyond the visibility bounds");
        const change = changed(result);
        expect(change).toHaveProperty("visibility_aabb");
        grown = String(node(after, "Fx").properties.visibility_aabb);
        expect(change.visibility_aabb).toBe(grown);
      },
    });
    const half = Number(/AABB\((-?[\d.]+)/.exec(grown)?.[1]);
    expect(half).toBeLessThan(-12);
    const info = await session.ok<Info>("get_particle_info", { path: "Fx" });
    expect(info.warnings).toEqual([]);
    // Slower particles never shrink the bounds.
    const slower = await session.ok<Fitted>("set_particle_material", { path: "Fx", velocity: [1, 2] });
    expect(slower.bounds_fitted).toBe(false);
    expect((await session.ok<Info>("get_particle_info", { path: "Fx" })).visibility_aabb).toBe(grown);
    const kept = await session.ok<Fitted>("set_particle_material", { path: "Fx", velocity: [30, 40], fit_bounds: false });
    expect(kept.bounds_fitted).toBe(false);
    expect(kept.warnings.join(" ")).toContain("beyond the visibility bounds");
    expect(changed(kept)).not.toHaveProperty("visibility_aabb");
    const own = await session.ok<Fitted>("set_particle_material", { path: "Fx", velocity: [30, 40], properties: { visibility_aabb: [-1, -1, -1, 2, 2, 2] } });
    expect(own.bounds_fitted).toBe(false);
    await session.ok("create_particles", { name: "Cpu", kind: "cpu" });
    expect((await session.ok<Fitted>("set_particle_material", { path: "Cpu", velocity: [30, 40] })).bounds_fitted).toBe(false);
    await reopenClean(session, BOUNDS);

    await session.ok("open_scene", { path: BOUNDS_2D });
    await session.ok("create_particles", { name: "Fx" });
    await session.ok("save_scene");
    await editCycle<Fitted>(session, {
      scene: BOUNDS_2D,
      call: () => session.ok<Fitted>("set_particle_material", { path: "Fx", velocity: [400, 500] }),
      live: (result) => {
        expect(result.bounds_fitted).toBe(true);
        expect(changed(result)).toHaveProperty("visibility_rect");
      },
      restart: false,
    });
    await reopenClean(session, BOUNDS_2D);
  });
});
