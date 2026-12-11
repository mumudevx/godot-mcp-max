import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { SHADED, fileText, refusedUnchanged, res, startResourceSession } from "../helpers/resource-tools.js";

type Props = Record<string, unknown>;
const builtin = (value: unknown): { $builtin: string; properties: Props } => value as { $builtin: string; properties: Props };

const TEXTURED = res("made/textured.gdshader");
const TEXTURED_CODE = "shader_type spatial;\nuniform sampler2D noise_tex;\nuniform vec4 tint : source_color = vec4(1.0);\nvoid fragment() {\n\tALBEDO = texture(noise_tex, UV).rgb * tint.rgb;\n}\n";

/** Message and hint of an error, where the value parser puts its details. */
const full = (err: { message: string; hint?: string }): string => `${err.message} ${err.hint ?? ""}`;

describe('the {"$new": "Class", "properties": {...}} value form', () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
    await session.ok("create_shader", { path: TEXTURED, content: TEXTURED_CODE });
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("creates nested resources for a node property as one undo step, saved as sub-resources", async () => {
    await editCycle<EditFields>(session, {
      scene: SHADED,
      call: () =>
        session.ok<EditFields>("update_property", {
          path: "Box",
          property: "material_override",
          value: {
            $new: "StandardMaterial3D",
            properties: {
              albedo_color: "orange",
              albedo_texture: { $new: "NoiseTexture2D", properties: { width: 64, height: 64, noise: { $new: "FastNoiseLite", properties: { frequency: 0.05 } } } },
            },
          },
        }),
      live: (_result, after) => {
        const material = builtin(node(after, "Box").properties.material_override);
        expect(material.$builtin).toBe("StandardMaterial3D");
        expect(material.properties.albedo_color).toBe("Color(1, 0.64705884, 0, 1)");
        const texture = builtin(material.properties.albedo_texture);
        expect(texture.$builtin).toBe("NoiseTexture2D");
        expect(texture.properties.width).toBe(64);
        expect(builtin(texture.properties.noise).properties.frequency).toBeCloseTo(0.05, 5);
      },
      disk: (text) => {
        expect(nodeBlock(text, "Box", ".")).toMatch(/material_override = SubResource\("StandardMaterial3D_\w+"\)/);
        expect(text).toMatch(/\[sub_resource type="FastNoiseLite"/);
        expect(text).toMatch(/\[sub_resource type="NoiseTexture2D"/);
      },
    });
  });

  it("sets dynamic properties in order (Curve points after point_count) and replaces a mesh with a new one", async () => {
    await session.ok("open_scene", { path: SHADED });
    await session.ok("update_property", { path: "Particles", property: "process_material", value: { $new: "ParticleProcessMaterial", properties: { scale_curve: { $new: "CurveTexture", properties: { curve: { $new: "Curve", properties: { point_count: 2, "point_1/position": [1, 0], "point_0/position": [0, 1] } } } } } } });
    await session.ok("update_property", { path: "Box", property: "mesh", value: { $new: "SphereMesh", properties: { radius: 2, height: 4 } } });
    const d = await dump(session);
    const curve = builtin(builtin(builtin(node(d, "Particles").properties.process_material).properties.scale_curve).properties.curve);
    expect(curve.$builtin).toBe("Curve");
    expect(curve.properties.point_count).toBe(2);
    expect(builtin(node(d, "Box").properties.mesh).properties).toMatchObject({ radius: 2, height: 4 });
    await reopenClean(session, SHADED);
  });

  it("limits nesting to four levels", async () => {
    await session.ok("open_scene", { path: SHADED });
    const four = { $new: "StandardMaterial3D", properties: { next_pass: { $new: "StandardMaterial3D", properties: { next_pass: { $new: "StandardMaterial3D", properties: { next_pass: { $new: "StandardMaterial3D" } } } } } } };
    await session.ok("update_property", { path: "Box", property: "material_override", value: four });
    const five = { $new: "StandardMaterial3D", properties: { next_pass: four } };
    const refused = await rejected(session, "update_property", { path: "Box", property: "material_overlay", value: five }, "invalid_params");
    expect(full(refused)).toContain("at most 4 levels deep");
    await reopenClean(session, SHADED);
  });

  it("refuses wrong classes, unknown classes and properties with suggestions, and malformed forms", async () => {
    await session.ok("open_scene", { path: SHADED });
    const wrong = await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "StandardMaterial3D" } }, "invalid_params");
    expect(full(wrong)).toContain("A StandardMaterial3D is not a Mesh");
    expect(full(wrong)).toContain("Classes that fit: ArrayMesh, BoxMesh");
    expect(full(wrong)).not.toMatch(/null Classes/);
    const unknown = await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMsh" } }, "invalid_params");
    expect(full(unknown)).toContain("There is no Resource class named BoxMsh");
    expect(full(unknown)).toContain("BoxMesh");
    const notResource = await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "Node3D" } }, "invalid_params");
    expect(full(notResource)).toContain("not a Resource class");
    const property = await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMesh", properties: { sise: [1, 1, 1] } } }, "invalid_params");
    expect(full(property)).toContain("BoxMesh has no property sise");
    expect(full(property)).toContain("size");
    await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMesh", properties: { size: "big" } } }, "invalid_params");
    await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMesh", properties: { resource_path: "res://x.tres" } } }, "invalid_params");
    await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMesh", extra: 1 } }, "invalid_params");
    await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: "BoxMesh", properties: [1] } }, "invalid_params");
    await rejected(session, "update_property", { path: "Box", property: "mesh", value: { $new: 3 } }, "invalid_params");
    await reopenClean(session, SHADED);
  });

  it("works in resource files: create_resource and edit_resource build sub-resources", async () => {
    const made = res("made/ramp_tex.tres");
    await session.ok("create_resource", { path: made, type: "GradientTexture1D", properties: { gradient: { $new: "Gradient", properties: { colors: ["black", "white"] } }, width: 32 } });
    const text = fileText(session, made);
    expect(text).toMatch(/\[sub_resource type="Gradient"/);
    expect(text).toContain("width = 32");
    await session.ok("edit_resource", { path: made, properties: { gradient: { $new: "Gradient", properties: { colors: ["red", "green", "blue"] } } } });
    expect(fileText(session, made)).toContain("colors = PackedColorArray(1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1)");
    const wrong = await refusedUnchanged(session, "edit_resource", { path: made, properties: { gradient: { $new: "Curve" } } }, [made], "invalid_params");
    expect(full(wrong)).toContain("A Curve is not a Gradient");
  });

  it("works in shader parameters: a new noise texture for a sampler uniform", async () => {
    await session.ok("open_scene", { path: SHADED });
    await session.ok("assign_shader_material", { path: "Box", shader: TEXTURED });
    const set = await session.ok<{ changes: Array<{ param: string; value: unknown }> }>("set_shader_param", {
      path: "Box",
      param: "noise_tex",
      value: { $new: "NoiseTexture2D", properties: { width: 32, height: 32, noise: { $new: "FastNoiseLite" } } },
    });
    expect(set.changes[0]).toMatchObject({ param: "noise_tex", value: { $resource: null, class: "NoiseTexture2D" } });
    const wrong = await rejected(session, "set_shader_param", { path: "Box", param: "noise_tex", value: { $new: "Gradient" } }, "invalid_params");
    expect(full(wrong)).toContain("Texture");
    await rejected(session, "set_shader_param", { path: "Box", param: "tint", value: { $new: "Gradient" } }, "invalid_params");
    await reopenClean(session, SHADED);
  });
});
