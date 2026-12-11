import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { dump, editCycle, node, rejected, reopenClean, type EditFields } from "../helpers/node-tools.js";
import { writeBatchProject } from "../helpers/batch-project.js";

/**
 * batch_set_property and batch_add_nodes: each call is one undo step that
 * undo, redo, save and a fresh editor agree with, and a call that fails
 * changes nothing.
 */

const MAIN = "res://main.tscn";
const HEAVY = "res://stress/heavy.tscn";

interface Change {
  property: string;
  old_value: unknown;
  value: unknown;
  unchanged?: boolean;
}

interface SetResult extends EditFields {
  changed: Array<{ path: string; changes: Change[] }>;
  unchanged: number;
  skipped: Array<{ path: string; reason: string }>;
  matched: number;
  dry_run: boolean;
}

interface AddResult extends EditFields {
  added: Array<{ path: string; type: string }>;
  count: number;
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeBatchProject(dir));
}, 300_000);

afterAll(async () => {
  await session?.stop();
});

describe("batch_set_property", () => {
  it("sets a property on every node a selector matches as one undo step", async () => {
    await editCycle<SetResult>(session, {
      scene: MAIN,
      call: () => session.ok<SetResult>("batch_set_property", { targets: { type: "Node2D", exact: true }, property: "modulate", value: [1, 0, 0, 1] }),
      live: (result, after) => {
        expect(result.changed.map((c) => c.path)).toEqual([".", "Level", "Coins"]);
        expect(result.changed[0]?.changes).toEqual([{ property: "modulate", old_value: "Color(1, 1, 1, 1)", value: "Color(1, 0, 0, 1)" }]);
        expect(result).toMatchObject({ unchanged: 0, skipped: [], matched: 3, dry_run: false });
        for (const p of [".", "Level", "Coins"]) expect(node(after, p).properties.modulate).toBe("Color(1, 0, 0, 1)");
        expect(node(after, "Player").properties.modulate).toBe("Color(1, 1, 1, 1)");
      },
      disk: (text) => expect(text.match(/modulate = Color\(1, 0, 0, 1\)/g)).toHaveLength(3),
    });
  });

  it("skips listed nodes that lack the property, scales and offsets numbers and vectors", async () => {
    await reopenClean(session, MAIN);
    await editCycle<SetResult>(session, {
      scene: MAIN,
      call: () => session.ok<SetResult>("batch_set_property", { targets: ["Camera2D", "Player", "Coins"], property: "zoom", scale: 2 }),
      live: (result, after) => {
        expect(result.changed).toEqual([{ path: "Camera2D", changes: [{ property: "zoom", old_value: "Vector2(1, 1)", value: "Vector2(2, 2)" }] }]);
        expect(result.skipped.map((s) => s.path)).toEqual(["Player", "Coins"]);
        expect(result.skipped[0]?.reason).toContain("zoom");
        expect(node(after, "Camera2D").properties.zoom).toBe("Vector2(2, 2)");
      },
      restart: false,
    });
    const offset = await session.ok<SetResult>("batch_set_property", { targets: { type: "Node2D", exact: true }, property: "z_index", offset: 3 });
    expect(offset.changed.map((c) => c.changes[0]?.value)).toEqual([3, 3, 3]);
    const again = await session.ok<SetResult>("batch_set_property", { targets: { type: "Node2D", exact: true }, property: "z_index", offset: 0 });
    expect(again).toMatchObject({ changed: [], unchanged: 3, undo_action: null });
    const scaled = await session.ok<SetResult>("batch_set_property", { targets: ["Player"], property: "position", scale: [2, 0.5], offset: [1, 1] });
    expect(scaled.changed[0]?.changes).toEqual([{ property: "position", old_value: "Vector2(50, 50)", value: "Vector2(101, 26)" }]);
    // Every node skipped: the call is refused and lists why.
    const colour = await session.fail("batch_set_property", { targets: ["Player", "Camera2D"], property: "modulate", scale: 2 });
    const skipped = (colour.data as { skipped: Array<{ path: string; reason: string }> }).skipped;
    expect(skipped.map((s) => s.path)).toEqual(["Player", "Camera2D"]);
    expect(skipped[0]?.reason).toContain("numbers and vectors");
  });

  it("sets several properties at once and reports a dry run without changing anything", async () => {
    await reopenClean(session, MAIN);
    const before = await dump(session);
    const dry = await session.ok<SetResult>("batch_set_property", {
      targets: { type: "Node2D", name_pattern: "C*" },
      properties: { visible: false, "position:x": 7 },
      dry_run: true,
    });
    expect(dry.changed.map((c) => c.path)).toEqual(["Camera2D", "Coins"]);
    expect(dry.changed[0]?.changes).toEqual([
      { property: "visible", old_value: true, value: false },
      // The RemoteTransform2D on Player moves the camera in the editor too.
      { property: "position:x", old_value: 50, value: 7 },
    ]);
    expect(dry).toMatchObject({ dry_run: true, undo_action: null });
    const after = await dump(session);
    expect(after.nodes).toEqual(before.nodes);
    expect(after.history).toEqual(before.history);
    expect(after.unsaved).toBe(before.unsaved);
  });

  it("refuses calls that would change nothing or too much, and a failing call changes nothing", async () => {
    await reopenClean(session, MAIN);
    const none = await rejected(session, "batch_set_property", { targets: ["Coins", "Level"], property: "zoom", value: [2, 2] }, "invalid_params");
    expect(none.data).toMatchObject({ matched: 2 });
    const tooMany = await rejected(session, "batch_set_property", { targets: { type: "Node" }, property: "visible", value: false, limit: 2 }, "invalid_params");
    expect(tooMany.message).toContain("limit");
    await rejected(session, "batch_set_property", { targets: { type: "Sprite3D" }, property: "visible", value: false }, "not_found");
    await rejected(session, "batch_set_property", { targets: {}, property: "visible", value: false }, "invalid_params");
    await rejected(session, "batch_set_property", { targets: ["Nope"], property: "visible", value: false }, "not_found");
    await rejected(session, "batch_set_property", { targets: ["Player"], property: "position", value: [1, 1], scale: 2 }, "invalid_params");
    // The first node's value is planned, the second node's value is bad: nothing is applied.
    const bad = await rejected(session, "batch_set_property", { targets: ["Camera2D", "Coins"], properties: { position: [3, 4], rotation: "fast" } }, "invalid_params");
    expect(bad.message).toContain("Camera2D");
  });
});

describe("batch_add_nodes", () => {
  it("adds a tree of nodes, instances and children of earlier entries as one undo step", async () => {
    await reopenClean(session, MAIN);
    await editCycle<AddResult>(session, {
      scene: MAIN,
      call: () =>
        session.ok<AddResult>("batch_add_nodes", {
          nodes: [
            {
              type: "Node2D",
              name: "Group",
              groups: ["pickups"],
              children: [
                { type: "Sprite2D", name: "Icon", properties: { texture: "res://art/coin.png", position: [4, 4] } },
                { type: "Label", properties: { text: "hi" } },
              ],
            },
            { scene: "res://items/coin.tscn", parent: "Group", name: "Gold", properties: { position: [10, 0] } },
            { type: "Marker2D", parent: "Group/Icon" },
            { type: "Node2D", name: "Coins" },
          ],
        }),
      live: (result, after) => {
        expect(result.added).toEqual([
          { path: "Group", type: "Node2D" },
          { path: "Group/Icon", type: "Sprite2D" },
          { path: "Group/Label", type: "Label" },
          { path: "Group/Gold", type: "Area2D" },
          { path: "Group/Icon/Marker2D", type: "Marker2D" },
          { path: "Coins2", type: "Node2D" },
        ]);
        expect(result.count).toBe(6);
        expect(node(after, "Group").groups).toEqual(["pickups"]);
        expect(node(after, "Group/Gold").instance).toBe("res://items/coin.tscn");
        expect(node(after, "Group/Gold").properties.position).toBe("Vector2(10, 0)");
        expect(node(after, "Group/Label").properties.text).toBe("hi");
        expect(node(after, "Group/Gold/CollisionShape2D").owner).not.toBe(".");
      },
      disk: (text) => {
        expect(text).toMatch(/\[node name="Gold" parent="Group"[^\]\n]* instance=ExtResource\(/);
        expect(text).toMatch(/\[node name="Marker2D" type="Marker2D" parent="Group\/Icon"[^\]\n]*\]/);
        expect(text).toMatch(/\[node name="Coins2" type="Node2D" parent="\."[^\]\n]*\]/);
      },
    });
  });

  it("generates nodes on a grid, a line and a circle, in 2D and 3D", async () => {
    await reopenClean(session, MAIN);
    await editCycle<AddResult>(session, {
      scene: MAIN,
      call: () =>
        session.ok<AddResult>("batch_add_nodes", {
          template: { scene: "res://items/coin.tscn" },
          count: 20,
          name_format: "Coin{n}",
          parent: "Coins",
          grid: { columns: 5, spacing: [32, 16], origin: [10, 10] },
        }),
      live: (result, after) => {
        expect(result.added.map((a) => a.path)).toEqual(Array.from({ length: 20 }, (_, i) => `Coins/Coin${i + 1}`));
        for (let i = 0; i < 20; i++) {
          expect(node(after, `Coins/Coin${i + 1}`).properties.position).toBe(`Vector2(${10 + (i % 5) * 32}, ${10 + Math.floor(i / 5) * 16})`);
        }
      },
      restart: false,
    });
    const line = await session.ok<AddResult>("batch_add_nodes", { template: { type: "Marker2D" }, count: 3, name_format: "Step{i}", line: { from: [0, 0], to: [20, 10] } });
    expect(line.added.map((a) => a.path)).toEqual(["Step0", "Step1", "Step2"]);
    const lineDump = await dump(session);
    expect(["Step0", "Step1", "Step2"].map((p) => node(lineDump, p).properties.position)).toEqual(["Vector2(0, 0)", "Vector2(10, 5)", "Vector2(20, 10)"]);
    await session.ok("batch_add_nodes", { template: { type: "Marker2D", name: "Ring" }, count: 4, circle: { center: [100, 100], radius: 10 } });
    const ring = await dump(session);
    const ringPositions = ["Ring1", "Ring2", "Ring3", "Ring4"].map((p) => String(node(ring, p).properties.position));
    expect(ringPositions[0]).toBe("Vector2(110, 100)");
    expect(ringPositions[1]).toMatch(/^Vector2\(100(\.0+\d*)?, 110\)$|^Vector2\(100, 110\)$/);
    await session.ok("open_scene", { path: HEAVY });
    const lights = await session.ok<AddResult>("batch_add_nodes", { template: { type: "OmniLight3D" }, count: 2, grid: { columns: 2, spacing: 4 } });
    expect(lights.added.map((a) => a.path)).toEqual(["OmniLight3D1", "OmniLight3D2"]);
    const heavy = await dump(session);
    expect(String(node(heavy, "OmniLight3D2").properties.transform)).toContain("4, 0, 0)");
    await session.ok("internal.close_scene", { scene: HEAVY });
  });

  it("refuses bad entries by name and adds nothing", async () => {
    await reopenClean(session, MAIN);
    const nested = await rejected(session, "batch_add_nodes", {
      nodes: [{ type: "Node2D", name: "Ok" }, { type: "Node2D", children: [{ type: "Label", properties: { text: "x", size: "huge" } }] }],
    }, "invalid_params");
    expect(nested.message).toContain("nodes[1].children[0]");
    const unknown = await rejected(session, "batch_add_nodes", { nodes: [{ type: "Node2D" }, { type: "Sprite9D" }] }, "invalid_params");
    expect(unknown.message).toContain("nodes[1].type");
    const parent = await rejected(session, "batch_add_nodes", { nodes: [{ type: "Node2D", parent: "Nope" }] }, "not_found");
    expect(parent.message).toContain("nodes[0]");
    await rejected(session, "batch_add_nodes", { nodes: [{ type: "Node2D", children: [{ type: "Node2D", parent: "." }] }] }, "invalid_params");
    await rejected(session, "batch_add_nodes", { nodes: [{ scene: MAIN }] });
    await rejected(session, "batch_add_nodes", { template: { type: "Node2D" }, count: 1001 }, "invalid_params");
    await rejected(session, "batch_add_nodes", { template: { type: "Node2D" } }, "invalid_params");
    await rejected(session, "batch_add_nodes", { template: { type: "Node2D" }, count: 2, name_format: "Same" }, "invalid_params");
    await rejected(session, "batch_add_nodes", { template: { type: "Node2D" }, count: 2, positions: [[0, 0]] }, "invalid_params");
    await rejected(session, "batch_add_nodes", { nodes: [{ type: "Node2D" }], template: { type: "Node2D" }, count: 1 }, "invalid_params");
    await rejected(session, "batch_add_nodes", { nodes: [{ type: "Node2D", colour: 1 }] }, "invalid_params");
    const big = Array.from({ length: 1001 }, () => ({ type: "Node" }));
    await rejected(session, "batch_add_nodes", { nodes: big }, "invalid_params");
  });
});
