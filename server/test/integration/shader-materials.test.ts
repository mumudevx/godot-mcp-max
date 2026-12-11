import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import {
  FLAT,
  FLAT_2D,
  FLAT_MATERIAL,
  SHADED,
  addResourceFixture,
  fileText,
  globalHistory,
  res,
  startResourceSession,
} from "../helpers/resource-tools.js";
import { playGame, RUNTIME_ALLOWED_ERRORS, startRuntimeSession } from "../helpers/runtime-tools.js";
import type { ShaderParams } from "../helpers/shader-tools.js";

interface Assigned extends EditFields {
  path: string;
  target: string;
  shader: string;
  material: { class: string; path?: string; shader?: string | null };
  shared: boolean;
  replaced: { class: string; path?: string; shader?: string | null } | null;
  params_set: Array<{ param: string; old_value: unknown; value: unknown; type: string }>;
}

interface SetParams {
  material: { class: string; path?: string; node?: string; target?: string };
  changes: Array<{ param: string; old_value: unknown; value: unknown; type: string; reset?: boolean; unchanged?: boolean }>;
  scene?: string;
  unsaved?: boolean;
  resource?: string;
  saved?: boolean;
  undo_action: string | null;
  game?: boolean;
}

const PARTICLES_SHADER = res("made/particles.gdshader");
const FOG_SHADER = res("made/fog.gdshader");
const INSTANCED = res("made/instanced.gdshader");
const INSTANCED_CODE =
  "shader_type spatial;\nuniform vec4 base : source_color = vec4(1.0);\ninstance uniform float pulse = 0.5;\nvoid fragment() {\n\tALBEDO = base.rgb * pulse;\n}\n";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

describe("assign_shader_material", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
    await session.ok("create_shader", { path: PARTICLES_SHADER, shader_type: "particles", template: "basic" });
    await session.ok("create_shader", { path: FOG_SHADER, shader_type: "fog", template: "uniform_density" });
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("gives a 3D node a new material on material_override with uniform values, as one undo step", async () => {
    await editCycle<Assigned>(session, {
      scene: SHADED,
      call: () => session.ok<Assigned>("assign_shader_material", { path: "Box", shader: FLAT, params: { color: "magenta", strength: 0.5 } }),
      live: (result, after) => {
        expect(result).toMatchObject({
          path: "Box",
          target: "material_override",
          shader: FLAT,
          material: { class: "ShaderMaterial", shader: FLAT },
          shared: false,
          replaced: null,
          undo_action: "Assign flat.gdshader to Box",
        });
        expect(result.params_set).toEqual([
          { param: "color", old_value: null, value: "Color(1, 0, 1, 1)", type: "Color" },
          { param: "strength", old_value: null, value: 0.5, type: "float" },
        ]);
        const material = builtin(node(after, "Box").properties.material_override);
        expect(material.$builtin).toBe("ShaderMaterial");
        expect(material.properties.shader).toEqual({ $file: FLAT });
        expect(material.properties["shader_parameter/color"]).toBe("Color(1, 0, 1, 1)");
      },
      disk: (text) => {
        expect(nodeBlock(text, "Box", ".")).toMatch(/material_override = SubResource\("ShaderMaterial_\w+"\)/);
        expect(text).toContain("shader_parameter/color = Color(1, 0, 1, 1)");
        expect(text).toContain("shader_parameter/strength = 0.5");
      },
    });
  });

  it("uses material for 2D nodes, process_material for particles, and a mesh surface when asked", async () => {
    const rect = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Rect", shader: FLAT_2D });
    expect(rect).toMatchObject({ target: "material", shared: false });
    const particles = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Particles", shader: PARTICLES_SHADER });
    expect(particles.target).toBe("process_material");
    const fog = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Fog", shader: FOG_SHADER });
    expect(fog.target).toBe("material");
    const surface = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Standard", shader: FLAT, target: "surface_0" });
    expect(surface).toMatchObject({ target: "surface_0", replaced: null });
    const d = await dump(session);
    expect(builtin(node(d, "Rect").properties.material).properties.shader).toEqual({ $file: FLAT_2D });
    expect(builtin(node(d, "Particles").properties.process_material).properties.shader).toEqual({ $file: PARTICLES_SHADER });
    expect(builtin(node(d, "Standard").properties["surface_material_override/0"]).$builtin).toBe("ShaderMaterial");
    const replaced = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Standard", shader: FLAT });
    expect(replaced.replaced).toEqual({ class: "StandardMaterial3D", path: `${SHADED}::StandardMaterial3D_1` });
    await reopenClean(session, SHADED);
  });

  it("with share reuses the scene's material with that shader, preferring one built into the scene", async () => {
    await editCycle<Assigned>(session, {
      scene: SHADED,
      call: () => session.ok<Assigned>("assign_shader_material", { path: "Standard", shader: FLAT, share: true }),
      live: (result, after) => {
        // Box got its own material with this shader in the first test; it comes first in tree order.
        expect(result).toMatchObject({ shared: true, material: { class: "ShaderMaterial", shader: FLAT }, replaced: { class: "StandardMaterial3D" } });
        expect(result.material.path).toMatch(new RegExp(`^${SHADED}::ShaderMaterial_`));
        expect(node(after, "Standard").properties.material_override).toEqual(node(after, "Box").properties.material_override);
      },
      disk: (text) => {
        const box = /material_override = SubResource\("(ShaderMaterial_\w+)"\)/.exec(nodeBlock(text, "Box", "."))?.[1];
        expect(nodeBlock(text, "Standard", ".")).toContain(`material_override = SubResource("${box}")`);
        expect(text.match(/\[sub_resource type="ShaderMaterial"/g)).toHaveLength(2);
      },
      restart: false,
    });
    const none = await session.ok<Assigned>("assign_shader_material", { scene: SHADED, path: "Rect", shader: FLAT_2D, share: true });
    expect(none.shared).toBe(false);
    await reopenClean(session, SHADED);
  });

  it("refuses nodes without the target, shaders of the wrong type and bad params, changing nothing", async () => {
    await session.ok("open_scene", { path: SHADED });
    const plain = await rejected(session, "assign_shader_material", { path: "Plain", shader: FLAT }, "invalid_params");
    expect(plain.data).toMatchObject({ targets: [] });
    const unknown = await rejected(session, "assign_shader_material", { path: "Box", shader: FLAT, target: "materal" }, "invalid_params");
    expect((unknown.data as { targets: string[] }).targets).toEqual(expect.arrayContaining(["material_override", "material_overlay", "surface_0"]));
    const wrongType = await rejected(session, "assign_shader_material", { path: "Box", shader: FLAT_2D }, "invalid_params");
    expect(wrongType.data).toMatchObject({ expected_shader_type: "spatial", shader_type: "canvas_item" });
    const wrong2d = await rejected(session, "assign_shader_material", { path: "Rect", shader: FLAT }, "invalid_params");
    expect(wrong2d.data).toMatchObject({ expected_shader_type: "canvas_item" });
    const particles = await rejected(session, "assign_shader_material", { path: "Box", shader: PARTICLES_SHADER }, "invalid_params");
    expect(particles.data).toMatchObject({ target: "material_override", expected_shader_type: "spatial", shader_type: "particles" });
    const process = await rejected(session, "assign_shader_material", { path: "Particles", shader: FLAT, target: "process_material" }, "invalid_params");
    expect(process.data).toMatchObject({ expected_shader_type: "particles" });
    const param = await rejected(session, "assign_shader_material", { path: "Box", shader: FLAT, params: { colour: "red" } }, "not_found");
    expect((param.data as { suggestions: string[] }).suggestions).toContain("color");
    expect((await rejected(session, "assign_shader_material", { path: "Box", shader: FLAT, params: { strength: "lots" } }, "invalid_params")).message).toContain("strength");
    expect((await rejected(session, "assign_shader_material", { path: "Box", shader: res("none.gdshader") }, "not_found")).code).toBe("not_found");
    expect((await rejected(session, "assign_shader_material", { path: "Box", shader: res("loot.gd") }, "invalid_params")).code).toBe("invalid_params");
    expect((await rejected(session, "assign_shader_material", { path: "Nobody", shader: FLAT }, "not_found")).code).toBe("not_found");
  });
});

describe("set_shader_param and get_shader_params", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
    await session.ok("create_shader", { path: INSTANCED, content: INSTANCED_CODE });
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("reads the uniforms of the first shader material on a node, with values and defaults", async () => {
    await session.ok("open_scene", { path: SHADED });
    const params = await session.ok<ShaderParams>("get_shader_params", { path: "Painted" });
    expect(params).toMatchObject({
      material: { class: "ShaderMaterial", path: `${SHADED}::ShaderMaterial_1`, shader: FLAT, node: "Painted", target: "material_override" },
      shader: FLAT,
    });
    expect(params.params).toEqual([
      { name: "color", type: "vec4", value_type: "Color", hint: "source_color", default: "Color(1, 0, 0, 1)", value: "Color(1, 0, 0, 1)", changed: false, line: 4 },
      { name: "strength", type: "float", value_type: "float", hint: "hint_range(0.0, 1.0)", default: 1, value: 1, changed: false, line: 5 },
    ]);
    const file = await session.ok<ShaderParams>("get_shader_params", { path: "FileMat", target: "material_override" });
    expect(file.material).toMatchObject({ path: FLAT_MATERIAL });
    expect(file.params[0]).toMatchObject({ name: "color", value: "Color(0, 0, 1, 1)", changed: true });
    const resource = await session.ok<ShaderParams>("get_shader_params", { resource: FLAT_MATERIAL });
    expect(resource.material).toEqual({ class: "ShaderMaterial", path: FLAT_MATERIAL, shader: FLAT });
    expect(resource.params).toEqual(file.params);
  });

  it("sets uniforms of a material built into the scene as one undo step in its history", async () => {
    await editCycle<SetParams & EditFields>(session, {
      scene: SHADED,
      call: () => session.ok<SetParams & EditFields>("set_shader_param", { path: "Painted", params: { color: "#00ff00", strength: 0.25 } }),
      live: (result, after) => {
        expect(result).toMatchObject({
          material: { node: "Painted", target: "material_override" },
          undo_action: "Set 2 shader parameters on Painted",
          changes: [
            { param: "color", old_value: null, value: "Color(0, 1, 0, 1)", type: "Color" },
            { param: "strength", old_value: null, value: 0.25, type: "float" },
          ],
        });
        expect(builtin(node(after, "Painted").properties.material_override).properties["shader_parameter/color"]).toBe("Color(0, 1, 0, 1)");
      },
      disk: (text) => {
        expect(text).toContain("shader_parameter/color = Color(0, 1, 0, 1)");
        expect(text).toContain("shader_parameter/strength = 0.25");
      },
    });
    const read = await session.ok<ShaderParams>("get_shader_params", { scene: SHADED, path: "Painted" });
    expect(read.params.map((p) => [p.name, p.value, p.changed])).toEqual([["color", "Color(0, 1, 0, 1)", true], ["strength", 0.25, true]]);
    const reset = await session.ok<SetParams>("set_shader_param", { scene: SHADED, path: "Painted", param: "strength", value: null });
    expect(reset.changes).toEqual([{ param: "strength", old_value: 0.25, value: null, type: "Nil", reset: true }]);
    const afterReset = await session.ok<ShaderParams>("get_shader_params", { scene: SHADED, path: "Painted" });
    expect(afterReset.params[1]).toMatchObject({ value: 1, changed: false });
    const same = await session.ok<SetParams>("set_shader_param", { scene: SHADED, path: "Painted", param: "color", value: [0, 1, 0, 1] });
    expect(same).toMatchObject({ undo_action: null, changes: [{ param: "color", unchanged: true }] });
  });

  it("sets uniforms of a material file as a global step that saves the file", async () => {
    const before = await globalHistory(session);
    const tabsBefore = await session.ok<{ tabs: Array<{ path: string; unsaved: boolean }> }>("internal.scene_state");
    const set = await session.ok<SetParams>("set_shader_param", { scene: SHADED, path: "FileMat", param: "strength", value: 0.5 });
    expect(set).toMatchObject({ resource: FLAT_MATERIAL, saved: true, undo_action: "Set strength on flat_material.tres", changes: [{ param: "strength", value: 0.5 }] });
    expect(fileText(session, FLAT_MATERIAL)).toContain("shader_parameter/strength = 0.5");
    expect((await globalHistory(session)).history_count).toBe(before.history_count + 1);
    const state = await session.ok<{ tabs: Array<{ path: string; unsaved: boolean }> }>("internal.scene_state");
    expect(state.tabs, "the scene itself is not changed").toEqual(tabsBefore.tabs);
    await session.ok("internal.undo", { history: "global" });
    // A headless editor saves a parameter that was never set as null (the
    // dummy renderer knows no defaults), which loads as the shader's default.
    expect(fileText(session, FLAT_MATERIAL)).not.toContain("shader_parameter/strength = 0.5");
    await session.ok("internal.redo", { history: "global" });
    expect(fileText(session, FLAT_MATERIAL)).toContain("shader_parameter/strength = 0.5");
    const byResource = await session.ok<SetParams>("set_shader_param", { resource: FLAT_MATERIAL, param: "color", value: "white" });
    expect(byResource).toMatchObject({ resource: FLAT_MATERIAL, saved: true });
    expect(fileText(session, FLAT_MATERIAL)).toContain("shader_parameter/color = Color(1, 1, 1, 1)");
    await session.restart();
    const fresh = await session.ok<ShaderParams>("get_shader_params", { resource: FLAT_MATERIAL });
    expect(fresh.params.map((p) => [p.name, p.value])).toEqual([["color", "Color(1, 1, 1, 1)"], ["strength", 0.5]]);
  });

  it("parses texture paths for samplers and refuses instance uniforms naming where they are set", async () => {
    await session.ok("open_scene", { path: SHADED });
    await session.ok("assign_shader_material", { path: "Box", shader: INSTANCED });
    const instance = await rejected(session, "set_shader_param", { path: "Box", param: "pulse", value: 1 }, "invalid_params");
    expect(instance.hint).toContain("instance_shader_parameters/pulse");
    const listed = await session.ok<ShaderParams>("get_shader_params", { path: "Box" });
    expect(listed.params.map((p) => p.name)).toEqual(["base"]);
    await session.ok("internal.undo");
    await session.ok("create_shader", { path: res("made/textured.gdshader"), content: "shader_type spatial;\nuniform sampler2D tex : source_color;\nvoid fragment() {\n\tALBEDO = texture(tex, UV).rgb;\n}\n" });
    await session.ok("assign_shader_material", { path: "Box", shader: res("made/textured.gdshader") });
    const textured = await session.ok<SetParams>("set_shader_param", { path: "Box", param: "tex", value: "res://icon.svg" });
    expect(textured.changes[0]).toMatchObject({ param: "tex", value: { $resource: "res://icon.svg" } });
    await session.ok("internal.undo");
    await session.ok("internal.undo");
  });

  it("refuses unknown uniforms, bad values, other materials and nodes without one, changing nothing", async () => {
    await session.ok("open_scene", { path: SHADED });
    const unknown = await rejected(session, "set_shader_param", { path: "Painted", param: "colour", value: "red" }, "not_found");
    expect((unknown.data as { suggestions: string[] }).suggestions).toContain("color");
    const value = await rejected(session, "set_shader_param", { path: "Painted", params: { color: "red", strength: "much" } }, "invalid_params");
    expect(value.message).toContain("strength");
    const standard = await rejected(session, "set_shader_param", { path: "Standard", target: "material_override", param: "color", value: "red" }, "invalid_params");
    expect(standard.message).toContain("StandardMaterial3D");
    const none = await rejected(session, "set_shader_param", { path: "Standard", param: "color", value: "red" }, "not_found");
    expect(none.hint).toContain("assign_shader_material");
    expect((await rejected(session, "get_shader_params", { path: "Plain" }, "not_found")).code).toBe("not_found");
    expect((await rejected(session, "get_shader_params", { path: "Box", target: "material_override" }, "not_found")).code).toBe("not_found");
    expect((await rejected(session, "set_shader_param", { path: "Painted", param: "color" }, "invalid_params")).message).toContain("value");
    expect((await rejected(session, "set_shader_param", { path: "Painted" }, "invalid_params")).code).toBe("invalid_params");
    expect((await rejected(session, "set_shader_param", { resource: res("red.tres"), param: "a", value: 1 }, "invalid_params")).message).toContain("StandardMaterial3D");
    expect((await rejected(session, "set_shader_param", { resource: FLAT_MATERIAL, path: "Painted", param: "a", value: 1 }, "invalid_params")).code).toBe("invalid_params");
    expect((await rejected(session, "get_shader_params", {}, "invalid_params")).code).toBe("invalid_params");
    expect((await session.fail("get_shader_params", { path: "Painted", game: true })).code).toBe("game_not_running");
  });
});

describe("shader parameters in the running game", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({ mutate: (dir) => addResourceFixture(dir) });
    await playGame(session, SHADED);
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("reads and sets uniforms in the game only", async () => {
    const read = await session.ok<ShaderParams>("get_shader_params", { path: "Painted", game: true });
    expect(read).toMatchObject({ game: true, shader: FLAT, material: { node: "/root/Shaded/Painted", target: "material_override" } });
    expect(read.params.map((p) => [p.name, p.value])).toEqual([["color", "Color(1, 0, 0, 1)"], ["strength", 1]]);
    const set = await session.ok<SetParams>("set_shader_param", { path: "/root/Shaded/Painted", param: "color", value: "blue", game: true });
    expect(set).toMatchObject({ game: true, changes: [{ param: "color", value: "Color(0, 0, 1, 1)", type: "Color" }] });
    expect(set).not.toHaveProperty("undo_action");
    const again = await session.ok<ShaderParams>("get_shader_params", { path: "Painted", game: true });
    expect(again.params[0]).toMatchObject({ value: "Color(0, 0, 1, 1)", changed: true });
    const file = await session.ok<ShaderParams>("get_shader_params", { resource: FLAT_MATERIAL, game: true });
    expect(file.params[0]).toMatchObject({ value: "Color(0, 0, 1, 1)" });
    const editor = await session.ok<ShaderParams>("get_shader_params", { scene: SHADED, path: "Painted" });
    expect(editor.params[0]).toMatchObject({ value: "Color(1, 0, 0, 1)", changed: false });
    expect((await session.fail("set_shader_param", { path: "Painted", param: "colr", value: 1, game: true })).code).toBe("not_found");
    expect((await session.fail("get_shader_params", { path: "Nobody", game: true })).code).toBe("not_found");
    expect(fs.existsSync(path.join(session.projectDir, "resource_fixture", "flat.gdshader"))).toBe(true);
  });
});
