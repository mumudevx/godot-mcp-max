import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import {
  BOSS,
  copyPath,
  dump,
  editCycle,
  LEVEL,
  node,
  nodeBlock,
  NODE_ERRORS,
  paths,
  rejected,
  startNodeSession,
  type EditFields,
} from "../helpers/node-tools.js";

// Each test edits its own copy of a fixture scene, so the tests do not
// depend on each other's saved changes.
const COPIES = {
  "add.tscn": "node_fixture/nodes.tscn",
  "delete.tscn": "node_fixture/nodes.tscn",
  "duplicate.tscn": "node_fixture/nodes.tscn",
  "move.tscn": "node_fixture/nodes.tscn",
  "move2.tscn": "node_fixture/nodes.tscn",
  "rename.tscn": "node_fixture/nodes.tscn",
  "rules.tscn": "node_fixture/nodes.tscn",
  "stale.tscn": "node_fixture/nodes.tscn",
  "level_copy.tscn": "scene_fixture/level.tscn",
  "boss_copy.tscn": "scene_fixture/boss.tscn",
};

let session: ToolSession;
beforeAll(async () => {
  session = await startNodeSession(COPIES);
});
afterAll(async () => {
  await session?.stop(NODE_ERRORS);
});

type Result = EditFields & Record<string, unknown>;
const call = (method: string, params: Record<string, unknown>) => (): Promise<Result> => session.ok<Result>(method, params);

describe("add_node", () => {
  const scene = copyPath("add.tscn");

  it("adds a 3D node with properties of several types, saved and reloaded", async () => {
    await editCycle(session, {
      scene,
      call: call("add_node", {
        parent: "World",
        type: "MeshInstance3D",
        name: "Crate",
        properties: { position: [1, 2, 3], visible: false, cast_shadow: "Off", mesh: null, sorting_offset: 2.5 },
      }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "World/Crate", name: "Crate", type: "MeshInstance3D", parent: "World", index: 1, undo_action: "Add node Crate" });
        const crate = node(after, "World/Crate");
        expect(crate).toMatchObject({ class: "MeshInstance3D", owner: ".", index: 1 });
        expect(crate.properties).toMatchObject({ transform: "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)", visible: false, cast_shadow: 0, sorting_offset: 2.5 });
      },
      disk: (text) => {
        const block = nodeBlock(text, "Crate", "World");
        expect(block).toContain('type="MeshInstance3D"');
        expect(block).toContain("visible = false");
        expect(block).toContain("cast_shadow = 0");
        expect(block).toContain("sorting_offset = 2.5");
      },
    });
  });

  it("adds a 2D node at an index with the default name made unique", async () => {
    await editCycle(session, {
      scene,
      call: call("add_node", { type: "Node3D", index: 0 }),
      live: (result, after, before) => {
        expect(result).toMatchObject({ path: "Node3D", name: "Node3D", type: "Node3D", parent: ".", index: 0 });
        expect(paths(after)[1]).toBe("Node3D");
        expect(after.nodes.length).toBe(before.nodes.length + 1);
      },
      restart: false,
    });
    const second = await session.ok<Result>("add_node", { type: "Node3D", index: 1 });
    expect(second).toMatchObject({ name: "Node3D2", index: 1 });
    const clash = await session.ok<Result>("add_node", { type: "Sprite2D", name: "World" });
    expect(clash).toMatchObject({ name: "World2", path: "World2" });
    const sprite = await session.ok<Result>("add_node", { type: "Sprite2D", parent: "Other" });
    expect(sprite).toMatchObject({ path: "Other/Sprite2D", type: "Sprite2D" });
  });

  it("adds a Control with the editor's default size and a script class", async () => {
    await editCycle(session, {
      scene,
      call: call("add_node", { parent: "UI", type: "ColorRect", properties: { color: "#00ff00", modulate: "red" } }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "UI/ColorRect", type: "ColorRect" });
        expect(node(after, "UI/ColorRect").properties).toMatchObject({ color: "Color(0, 1, 0, 1)", modulate: "Color(1, 0, 0, 1)", offset_right: 40, offset_bottom: 40 });
      },
      disk: (text) => expect(nodeBlock(text, "ColorRect", "UI")).toContain("offset_right = 40.0"),
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("add_node", { type: "FixtureTurret", properties: { power: 9 } }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "FixtureTurret", name: "FixtureTurret", type: "Node3D", script: "res://node_fixture/turret.gd" });
        expect(node(after, "FixtureTurret").properties).toMatchObject({ power: 9 });
      },
      disk: (text) => {
        const block = nodeBlock(text, "FixtureTurret", ".");
        expect(block).not.toContain("transform");
        expect(block).toContain('type="Node3D"');
        expect(block).toContain("power = 9");
        expect(block).toContain("script = ExtResource(");
      },
    });
  });

  it("attaches a script file and refuses bad input without changing anything", async () => {
    await session.ok("open_scene", { path: scene });
    const added = await session.ok<Result>("add_node", { type: "Node", name: "Brain", script: "res://node_fixture/receiver.gd" });
    expect(added).toMatchObject({ script: "res://node_fixture/receiver.gd", type: "Node" });
    const unknown = await rejected(session, "add_node", { type: "Sprite2d" }, "invalid_params");
    expect(unknown.data?.suggestions).toContain("Sprite2D");
    await rejected(session, "add_node", { type: "Node2D", parent: "Nope" }, "not_found");
    await rejected(session, "add_node", { type: "Node2D", name: "a/b" }, "invalid_params");
    await rejected(session, "add_node", { type: "Node2D", name: "a.b" }, "invalid_params");
    await rejected(session, "add_node", { type: "Node2D", name: " x" }, "invalid_params");
    await rejected(session, "add_node", { type: "CanvasItem" }, "invalid_params");
    await rejected(session, "add_node", { type: "BoxMesh" }, "invalid_params");
    await rejected(session, "add_node", { type: "Node2D", index: 99 }, "invalid_params");
    await rejected(session, "add_node", { type: "Node2D", properties: { nope: 1 } }, "invalid_params");
    await rejected(session, "add_node", { type: "Node2D", properties: { position: "far" } }, "invalid_params");
    await rejected(session, "add_node", { type: "Node3D", script: "res://scene_fixture/enemy.gd" }, "invalid_params");
    await rejected(session, "add_node", { type: "FixtureTurret", script: "res://node_fixture/receiver.gd" }, "invalid_params");
    await rejected(session, "add_node", { type: "Node", script: "res://missing.gd" }, "not_found");
  });
});

describe("delete_node", () => {
  const scene = copyPath("delete.tscn");

  it("deletes a subtree with groups and connections in both directions; undo restores all of it", async () => {
    await editCycle(session, {
      scene,
      call: call("delete_node", { path: "World" }),
      live: (result, after, before) => {
        expect(result).toMatchObject({ path: "World", type: "Node3D", descendants: 2, connections_removed: 3, undo_action: "Delete node World" });
        expect(paths(after).filter((p) => p.startsWith("World"))).toEqual([]);
        expect(after.nodes.length).toBe(before.nodes.length - 3);
        expect(node(after, "Timer").connections.map((c) => c.target)).toEqual(["Receiver"]);
      },
      disk: (text) => {
        expect(text).not.toContain('name="Mover"');
        expect(text).not.toContain('to="World/Mover"');
        expect(text).not.toContain('from="World/Mover"');
        expect(text).toContain('[connection signal="timeout" from="Timer" to="Receiver" method="_on_timeout"]');
      },
    });
  });

  it("refuses the root and missing nodes", async () => {
    await session.ok("open_scene", { path: scene });
    await rejected(session, "delete_node", { path: "." }, "invalid_params");
    await rejected(session, "delete_node", { path: "Nope" }, "not_found");
    await rejected(session, "delete_node", {}, "invalid_params");
  });
});

describe("duplicate_node", () => {
  const scene = copyPath("duplicate.tscn");

  it("copies descendants, groups, scripts and internal connections", async () => {
    await editCycle(session, {
      scene,
      call: call("duplicate_node", { path: "World/Mover" }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "World/Mover2", name: "Mover2", source: "World/Mover", descendants: 1, undo_action: "Duplicate node World/Mover" });
        const original = node(after, "World/Mover");
        const copy = node(after, "World/Mover2");
        expect(copy.index).toBe(original.index + 1);
        expect(copy.groups).toEqual(["movers"]);
        expect(copy.properties).toEqual(original.properties);
        expect(node(after, "World/Mover2/Child").owner).toBe(".");
        // The copy of Child signals the copy of Mover; outgoing connections to other nodes are copied as they are.
        expect(node(after, "World/Mover2/Child").connections.map((c) => c.target)).toEqual(["World/Mover2"]);
        expect(copy.connections.map((c) => `${c.signal}->${c.target}`)).toEqual(["fired->Receiver"]);
      },
      disk: (text) => {
        expect(nodeBlock(text, "Mover2", "World")).toContain('groups=["movers"]');
        expect(text).toContain('[connection signal="visibility_changed" from="World/Mover2/Child" to="World/Mover2" method="_on_timeout"]');
        expect(text).toContain('[connection signal="fired" from="World/Mover2" to="Receiver" method="_on_fired"]');
      },
    });
  });

  it("duplicates an instance as an instance, with a name, parent and index", async () => {
    await editCycle(session, {
      scene,
      call: call("duplicate_node", { path: "Widget", name: "Gadget", parent: "Other", index: 0 }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "Other/Gadget", name: "Gadget", source: "Widget" });
        expect(node(after, "Other/Gadget")).toMatchObject({ instance: "res://node_fixture/widget.tscn", index: 0, owner: "." });
        expect(node(after, "Other/Gadget/Button").owner).toBe("Other/Gadget");
      },
      disk: (text) => {
        const block = nodeBlock(text, "Gadget", "Other");
        expect(block).toContain("instance=ExtResource(");
        expect(block).not.toContain("script =");
        expect(block).not.toContain("type=");
      },
    });
  });

  it("makes a clashing name unique and refuses the root and bad parents", async () => {
    await session.ok("open_scene", { path: scene });
    expect(await session.ok<Result>("duplicate_node", { path: "Other", name: "World" })).toMatchObject({ path: "World2", name: "World2" });
    await rejected(session, "duplicate_node", { path: "." }, "invalid_params");
    await rejected(session, "duplicate_node", { path: "Other", name: "a:b" }, "invalid_params");
    await rejected(session, "duplicate_node", { path: "Other", parent: "Nope" }, "not_found");
    await rejected(session, "duplicate_node", { path: "Other", index: 99 }, "invalid_params");
  });
});

describe("move_node", () => {
  it("reparents keeping the global transform and fixes NodePaths and animation tracks", async () => {
    const scene = copyPath("move.tscn");
    await editCycle(session, {
      scene,
      call: call("move_node", { path: "World/Mover", parent: "Other" }),
      live: (result, after) => {
        expect(result).toMatchObject({
          path: "Other/Mover",
          old_path: "World/Mover",
          parent: "Other",
          index: 0,
          kept_global_transform: true,
          stale_references: [],
          undo_action: "Move node World/Mover",
        });
        expect(result.updated_references).toEqual(
          expect.arrayContaining([
            { node: "Follower", property: "remote_path" },
            { node: "Receiver", property: "target_path" },
            { node: "Receiver", property: "targets" },
            expect.objectContaining({ node: "Anim" }),
          ]),
        );
        const mover = node(after, "Other/Mover");
        expect(mover.properties.transform).toBe("Transform3D(0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 5.5, -1.5, 1.5)");
        expect(mover.owner).toBe(".");
        expect(node(after, "Other/Mover/Child").owner).toBe(".");
        expect(node(after, "Follower").properties.remote_path).toBe("../Other/Mover");
        expect(node(after, "Receiver").properties.target_path).toBe("../Other/Mover/Child");
        expect(node(after, "Receiver").properties.targets).toEqual(["../Other/Mover", "../Other"]);
        expect(node(after, "Timer").connections.map((c) => c.target)).toEqual(["Other/Mover", "Receiver"]);
      },
      disk: (text) => {
        expect(nodeBlock(text, "Mover", "Other")).toContain("Transform3D(0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 5.5, -1.5, 1.5)");
        expect(text).toContain('remote_path = NodePath("../Other/Mover")');
        expect(text).toContain('tracks/0/path = NodePath("Other/Mover:position")');
        expect(text).toContain('[connection signal="timeout" from="Timer" to="Other/Mover" method="_on_timeout"]');
      },
    });
  });

  it("reparents without keeping the global transform, and reorders", async () => {
    const scene = copyPath("move2.tscn");
    await editCycle(session, {
      scene,
      call: call("move_node", { path: "World/Mover", parent: "Other", keep_global_transform: false }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "Other/Mover", kept_global_transform: false });
        expect(node(after, "Other/Mover").properties.transform).toBe("Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3)");
      },
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("move_node", { path: "Timer", index: 0 }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "Timer", old_path: "Timer", parent: ".", index: 0 });
        expect(paths(after)[1]).toBe("Timer");
      },
      disk: (text) => expect(text.indexOf('[node name="Timer"')).toBeLessThan(text.indexOf('[node name="World"')),
    });
    const same = await session.ok<Result>("move_node", { path: "Timer", index: 0 });
    expect(same).toMatchObject({ unchanged: true, undo_action: null });
    // A 2D node keeps its global position too.
    await session.ok("open_scene", { path: copyPath("level_copy.tscn") });
    const moved = await session.ok<Result>("move_node", { path: "World/Player/Camera", parent: "UI" });
    expect(moved.path).toBe("UI/Camera");
    const level = await dump(session);
    expect(node(level, "UI/Camera").properties.position).toBe("Vector2(10, 20)");
  });

  it("reports NodePaths inside resource files as stale instead of changing the files", async () => {
    await session.ok("open_scene", { path: copyPath("stale.tscn") });
    await session.ok("add_resource", { path: "Receiver", property: "stats", resource: "res://node_fixture/focus.tres" });
    const moved = await session.ok<Result>("move_node", { path: "World/Mover", parent: "Other" });
    expect(moved.stale_references).toEqual([{ node: "Receiver", property: "stats:focus", reason: "inside the resource file res://node_fixture/focus.tres" }]);
    const renamed = await session.ok<Result>("rename_node", { path: "Other/Mover", name: "Walker" });
    expect(renamed.stale_references).toEqual([]);
  });

  it("refuses the root, its own subtree, name clashes and bad indexes", async () => {
    await session.ok("open_scene", { path: copyPath("move2.tscn") });
    await rejected(session, "move_node", { path: ".", index: 0 }, "invalid_params");
    await rejected(session, "move_node", { path: "Other", parent: "Other" }, "invalid_params");
    await rejected(session, "move_node", { path: "Other", parent: "Other/Mover" }, "invalid_params");
    await rejected(session, "move_node", { path: "Other" }, "invalid_params");
    await rejected(session, "move_node", { path: "Timer", index: 99 }, "invalid_params");
    await session.ok("add_node", { parent: "Other", type: "Node", name: "Timer" });
    await rejected(session, "move_node", { path: "Timer", parent: "Other" }, "already_exists");
  });
});

describe("rename_node", () => {
  const scene = copyPath("rename.tscn");

  it("renames and fixes the references to the node and its descendants", async () => {
    await editCycle(session, {
      scene,
      call: call("rename_node", { path: "World/Mover", name: "Walker" }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "World/Walker", old_path: "World/Mover", name: "Walker", old_name: "Mover", stale_references: [], undo_action: "Rename node World/Mover to Walker" });
        expect(node(after, "Receiver").properties.target_path).toBe("../World/Walker/Child");
        expect(node(after, "Follower").properties.remote_path).toBe("../World/Walker");
      },
      disk: (text) => {
        expect(nodeBlock(text, "Walker", "World")).toContain('groups=["movers"]');
        nodeBlock(text, "Child", "World/Walker");
        expect(text).toContain('tracks/0/path = NodePath("World/Walker:position")');
        expect(text).toContain('[connection signal="fired" from="World/Walker" to="Receiver" method="_on_fired"]');
      },
    });
  });

  it("renames the root", async () => {
    await editCycle(session, {
      scene,
      call: call("rename_node", { path: ".", name: "Stage" }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: ".", old_path: ".", name: "Stage", old_name: "Nodes" });
        expect(after.nodes.length).toBeGreaterThan(5);
      },
      disk: (text) => expect(nodeBlock(text, "Stage")).toContain('type="Node3D"'),
      restart: false,
    });
  });

  it("refuses invalid names and clashes without renaming to another name", async () => {
    await session.ok("open_scene", { path: scene });
    for (const bad of ["", "a.b", "a:b", "a@b", "a/b", 'a"b', "a%b", " a", "a "]) {
      await rejected(session, "rename_node", { path: "Other", name: bad }, "invalid_params");
    }
    await rejected(session, "rename_node", { path: "Other", name: "Timer" }, "already_exists");
    await rejected(session, "rename_node", { path: "Nope", name: "X" }, "not_found");
    const same = await session.ok<Result>("rename_node", { path: "Other", name: "Other" });
    expect(same).toMatchObject({ unchanged: true, undo_action: null });
  });
});

describe("instanced and inherited nodes", () => {
  it("allows property edits but refuses structure edits on editable instance children", async () => {
    const scene = copyPath("rules.tscn");
    await session.ok("open_scene", { path: scene });
    for (const [method, params] of [
      ["delete_node", { path: "Widget/Button" }],
      ["move_node", { path: "Widget/Button", parent: "." }],
      ["rename_node", { path: "Widget/Button", name: "B" }],
    ] as const) {
      const err = await rejected(session, method, params, "invalid_params");
      expect(err.data).toMatchObject({ instance_root: "Widget", instance: "res://node_fixture/widget.tscn" });
    }
    // The instance root itself belongs to this scene.
    const renamed = await session.ok<Result>("rename_node", { path: "Widget", name: "Gizmo" });
    expect(renamed.path).toBe("Gizmo");
    await editCycle(session, {
      scene,
      call: call("update_property", { path: "Gizmo/Button", property: "text", value: "Hi" }),
      disk: (text) => expect(nodeBlock(text, "Button", "Gizmo")).toContain('text = "Hi"'),
      restart: false,
    });
    // Duplicating an editable child gives the scene its own copy, as the editor does.
    const copy = await session.ok<Result>("duplicate_node", { path: "Gizmo/Button" });
    expect(copy.path).toBe("Gizmo/Button2");
    expect(node(await dump(session), "Gizmo/Button2").owner).toBe(".");
  });

  it("does not reach nodes inside an instance without editable children", async () => {
    await session.ok("open_scene", { path: copyPath("level_copy.tscn") });
    for (const [method, params] of [
      ["delete_node", { path: "World/Enemy/Body" }],
      ["update_property", { path: "World/Enemy/Body", property: "visible", value: false }],
      ["add_node", { parent: "World/Enemy/Hitbox", type: "Node" }],
    ] as const) {
      const err = await rejected(session, method, params, "invalid_params");
      expect(err.hint).toContain("World/Enemy");
      expect(err.data).toMatchObject({ instance_root: "World/Enemy", instance: "res://scene_fixture/enemy.tscn" });
    }
    await session.ok("update_property", { path: "World/EditableEnemy/Body", property: "visible", value: false });
  });

  it("refuses structure edits on nodes an inherited scene gets from its base", async () => {
    await session.ok("open_scene", { path: copyPath("boss_copy.tscn") });
    for (const [method, params] of [
      ["delete_node", { path: "Body" }],
      ["move_node", { path: "Hitbox", index: 0 }],
      ["rename_node", { path: "Hitbox/Shape", name: "S" }],
    ] as const) {
      const err = await rejected(session, method, params, "invalid_params");
      expect(err.data).toMatchObject({ inherited_from: "res://scene_fixture/enemy.tscn" });
    }
    await session.ok("rename_node", { path: ".", name: "BigBoss" });
    await session.ok("move_node", { path: "Crown", index: 0 });
    await session.ok("update_property", { path: "Body", property: "visible", value: false });
    await session.ok("delete_node", { path: "Crown" });
  });

  it("leaves the original fixture scenes alone", async () => {
    await session.ok("open_scene", { path: LEVEL });
    await session.ok("open_scene", { path: BOSS });
    expect((await dump(session)).unsaved).toBe(false);
  });
});
