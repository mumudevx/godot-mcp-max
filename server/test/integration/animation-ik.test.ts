import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { editCycle, node, nodeBlock, rejected, reopenClean, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { ANIMATION_ALLOWED_ERRORS, anim, startAnimationSession } from "../helpers/animation-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";
import { itSince } from "../helpers/version-gate.js";

// setup_ik_modifier in the editor: every type it knows, the targets and poles
// it creates, and its refusals. The modifiers moving bones in a running game
// are in animation-runtime.test.ts.

interface IkResult extends EditFields {
  path: string;
  class: string;
  type: string;
  skeleton: string;
  bones: { root?: string; middle?: string; tip: string; chain?: string[] };
  target?: string;
  target_path_from_modifier?: string;
  target_created?: boolean;
  pole?: string;
  pole_created?: boolean;
  created: boolean;
  active: boolean;
  warnings: string[];
  changes: Array<{ property: string; value: unknown }>;
}

const IK = anim("ik.tscn");
const IK_TWO = anim("ik_two.tscn");

/**
 * The types that need Godot 4.6: the SkeletonModifier3D IK solvers came then,
 * and AimModifier3D got node targets (in 4.5 it aims only at bones).
 */
const SINCE_46 = ["two_bone", "fabrik", "ccdik", "jacobian", "spline", "aim"];
const has46 = godotAtLeast("4.6");
const it46 = itSince("4.6", "the IK solver classes TwoBoneIK3D, FABRIK3D, CCDIK3D, JacobianIK3D and SplineIK3D");

const CLASSES: Record<string, string> = {
  two_bone: "TwoBoneIK3D",
  fabrik: "FABRIK3D",
  ccdik: "CCDIK3D",
  jacobian: "JacobianIK3D",
  spline: "SplineIK3D",
  look_at: "LookAtModifier3D",
  aim: "AimModifier3D",
  skeleton_ik: "SkeletonIK3D",
};

describe("setup_ik_modifier", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startAnimationSession({ stageCopies: ["ik.tscn", "ik_two.tscn"] });
  });

  afterAll(async () => {
    await session?.stop(ANIMATION_ALLOWED_ERRORS);
  });

  it46("adds a two-bone IK with a created target and pole in one undoable step", async () => {
    await editCycle<IkResult>(session, {
      scene: IK_TWO,
      call: () => session.ok<IkResult>("setup_ik_modifier", { skeleton: "Skeleton", type: "two_bone", root_bone: "Root", tip_bone: "Tip", create_target: true, name: "ArmIK" }),
      live: (result, after) => {
        expect(result).toMatchObject({
          path: "Skeleton/ArmIK",
          class: "TwoBoneIK3D",
          skeleton: "Skeleton",
          bones: { root: "Root", middle: "Mid", tip: "Tip", chain: ["Root", "Mid", "Tip"] },
          target: "ArmIKTarget",
          target_path_from_modifier: "../../ArmIKTarget",
          target_created: true,
          pole: "ArmIKPole",
          pole_created: true,
          created: true,
          active: true,
          warnings: [],
        });
        // The target starts at the tip bone (0, 2, 0); the pole beside the middle bone.
        expect(String(node(after, "ArmIKTarget").properties.transform)).toContain("0, 2, 0)");
        expect(String(node(after, "ArmIKPole").properties.transform)).toContain("0, 1, 1)");
        const props = node(after, "Skeleton/ArmIK").properties;
        expect(props["settings/0/target_node"]).toBe("../../ArmIKTarget");
        expect(props["settings/0/pole_node"]).toBe("../../ArmIKPole");
        expect(props["settings/0/middle_bone_name"]).toBe("Mid");
      },
      disk: (text) => {
        expect(nodeBlock(text, "ArmIK", "Skeleton")).toContain('settings/0/root_bone_name = "Root"');
        expect(text).toContain('[node name="ArmIKPole" type="Marker3D" parent="."');
      },
      allowedErrors: ANIMATION_ALLOWED_ERRORS,
    });
  });

  it("knows every modifier type of this Godot and fills its bones and target", async () => {
    await reopenClean(session, IK);
    for (const [type, cls] of Object.entries(CLASSES)) {
      const params: Record<string, unknown> = { skeleton: "Skeleton", type, tip_bone: "Tip", target: type === "spline" ? "Rail" : "Goal" };
      if (!["look_at", "aim"].includes(type)) params.root_bone = "Root";
      if (type === "two_bone") params.pole = "Pole";
      if (!has46 && SINCE_46.includes(type)) {
        // Before Godot 4.6: refused, naming the version.
        const refused = await rejected(session, "setup_ik_modifier", params, "unsupported_version");
        expect(refused.data, type).toMatchObject({ type, class: cls, min_godot: "4.6", available: ["look_at", "skeleton_ik"] });
        continue;
      }
      const result = await session.ok<IkResult>("setup_ik_modifier", params);
      expect(result.class, type).toBe(cls);
      expect(result.path).toBe(`Skeleton/${cls}`);
      if (type === "skeleton_ik") expect(result.warnings.join(" ")).toContain("start()");
      else expect(result.warnings, type).toEqual([]);
    }
    if (!has46) {
      await reopenClean(session, IK);
      return;
    }
    const props = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_node_properties", {
      path: "Skeleton/FABRIK3D",
      names: ["settings/0/root_bone_name", "settings/0/end_bone_name", "settings/0/target_node"],
    });
    expect(props.properties["settings/0/root_bone_name"]?.value).toBe("Root");
    expect(props.properties["settings/0/end_bone_name"]?.value).toBe("Tip");
    expect(props.properties["settings/0/target_node"]?.value).toBe("../../Goal");
    await reopenClean(session, IK);
  });

  it46("sets other properties, inactive modifiers, and warns about a missing target or pole", async () => {
    const result = await session.ok<IkResult>("setup_ik_modifier", { skeleton: "Skeleton", type: "fabrik", root_bone: "Root", tip_bone: "Tip", active: false, properties: { max_iterations: 7, influence: 0.5 } });
    expect(result).toMatchObject({ active: false, changes: [{ property: "max_iterations", value: 7 }, { property: "influence", value: 0.5 }] });
    expect(result.warnings.join(" ")).toContain("No target");
    const two = await session.ok<IkResult>("setup_ik_modifier", { skeleton: "Skeleton", type: "two_bone", root_bone: "Root", tip_bone: "Tip", target: "Goal" });
    expect(two.warnings.join(" ")).toContain("pole");
    const look = await session.ok<IkResult>("setup_ik_modifier", { skeleton: "Skeleton", type: "look_at", root_bone: "Root", tip_bone: "Mid", target: "Goal" });
    expect(look.warnings.join(" ")).toContain("root_bone is not used");
    await reopenClean(session, IK);
  });

  it46("refuses bad skeletons, bones, chains and targets with suggestions", async () => {
    const base = { skeleton: "Skeleton", root_bone: "Root", tip_bone: "Tip" };
    await rejected(session, "setup_ik_modifier", { ...base, skeleton: "Box", type: "fabrik" }, "invalid_params");
    const typo = await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", tip_bone: "Tpi" }, "not_found");
    expect(typo.hint).toContain("Tip");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", root_bone: "Tip", tip_bone: "Root" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { skeleton: "Skeleton", type: "fabrik", tip_bone: "Tip" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", target: "Dot" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "spline", target: "Goal" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", target: "Goal", create_target: true }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", pole: "Pole" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "two_bone", middle_bone: "Root" }, "invalid_params");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", properties: { nope: 1 } }, "not_found");
    await rejected(session, "setup_ik_modifier", { ...base, type: "fabrik", name: "Bad/Name" }, "invalid_params");
    const unknown = await rejected(session, "setup_ik_modifier", { ...base, type: "ragdoll" }, "invalid_params");
    expect(unknown.data?.available).toEqual(Object.keys(CLASSES));
  });
});
