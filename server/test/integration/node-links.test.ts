import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { copyPath, dump, editCycle, node, nodeBlock, NODE_ERRORS, rejected, startNodeSession, type EditFields } from "../helpers/node-tools.js";
import { godotAtLeast } from "../helpers/godot-version.js";

const COPIES = {
  "signals.tscn": "node_fixture/nodes.tscn",
  "groups.tscn": "node_fixture/nodes.tscn",
  "level_groups.tscn": "scene_fixture/level.tscn",
  "boss_groups.tscn": "scene_fixture/boss.tscn",
  "select.tscn": "node_fixture/nodes.tscn",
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

describe("connect_signal and disconnect_signal", () => {
  const scene = copyPath("signals.tscn");

  it("connects with binds and flags, saved as a [connection] line", async () => {
    await editCycle(session, {
      scene,
      call: call("connect_signal", {
        source: "Other",
        signal: "visibility_changed",
        target: "Receiver",
        method: "_on_pressed",
        flags: ["deferred", "one_shot"],
        binds: ["extra"],
      }),
      live: (result, after) => {
        expect(result).toMatchObject({
          source: "Other",
          signal: "visibility_changed",
          target: "Receiver",
          method: "_on_pressed",
          flags: ["deferred", "one_shot"],
          binds: ["extra"],
          unbinds: 0,
          method_exists: true,
          undo_action: "Connect Other.visibility_changed to Receiver._on_pressed",
        });
        expect(node(after, "Other").connections).toEqual([
          { signal: "visibility_changed", target: "Receiver", method: "_on_pressed", flags: 7, binds: ["extra"], unbinds: 0 },
        ]);
      },
      // Godot 4.7 writes a space after "binds=".
      disk: (text) => expect(text).toMatch(/\[connection signal="visibility_changed" from="Other" to="Receiver" method="_on_pressed" flags=7 binds= ?\["extra"\]\]/),
    });
  });

  it("connects with unbinds, and to a method that does not exist yet when allowed", async () => {
    // Before Godot 4.6 a scene cannot keep binds and unbinds of one connection.
    const both = godotAtLeast("4.6");
    if (!both) {
      const refused = await rejected(session, "connect_signal", { source: "World/Mover", signal: "fired", target: "Receiver", method: "_on_pressed", unbinds: 1, binds: ["b"] }, "unsupported_version");
      expect(refused.data).toEqual({ needed: "4.6" });
    }
    const binds = both ? ["b"] : [];
    await editCycle(session, {
      scene,
      call: call("connect_signal", { source: "World/Mover", signal: "fired", target: "Receiver", method: "_on_pressed", unbinds: 1, binds }),
      live: (result, after) => {
        expect(result).toMatchObject({ unbinds: 1, binds, flags: [] });
        expect(node(after, "World/Mover").connections).toContainEqual({ signal: "fired", target: "Receiver", method: "_on_pressed", flags: 2, binds, unbinds: 1 });
      },
      disk: (text) =>
        expect(text).toMatch(
          both
            ? /\[connection signal="fired" from="World\/Mover" to="Receiver" method="_on_pressed" (unbinds=1 binds= ?\["b"\]|binds= ?\["b"\] unbinds=1)\]/
            : /\[connection signal="fired" from="World\/Mover" to="Receiver" method="_on_pressed" unbinds=1\]/,
        ),
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("connect_signal", { source: "Timer", signal: "timeout", target: "Other", method: "_on_later", allow_missing_method: true }),
      live: (result) => expect(result).toMatchObject({ method_exists: false }),
      disk: (text) => expect(text).toContain('[connection signal="timeout" from="Timer" to="Other" method="_on_later"]'),
      restart: false,
    });
  });

  it("refuses duplicates, unknown signals and missing methods without changing anything", async () => {
    await session.ok("open_scene", { path: scene });
    const dup = await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_timeout" }, "already_exists");
    expect(dup.data?.connection).toMatchObject({ source: "Timer", target: "Receiver" });
    const sig = await rejected(session, "connect_signal", { source: "Timer", signal: "timout", target: "Receiver", method: "_on_timeout" }, "not_found");
    expect(sig.data?.suggestions).toContain("timeout");
    const method = await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_timeot" }, "invalid_params");
    expect(method.data?.suggestions).toContain("_on_timeout");
    await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "bad name" }, "invalid_params");
    await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Nope", method: "_on_timeout" }, "not_found");
    await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_fired", flags: ["sometimes"] }, "invalid_params");
    await rejected(session, "connect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_fired", unbinds: 40 }, "invalid_params");
  });

  it("disconnects a saved connection, and lists the existing ones when there is none", async () => {
    await editCycle(session, {
      scene,
      call: call("disconnect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_timeout" }),
      live: (result, after) => {
        expect(result).toMatchObject({ source: "Timer", signal: "timeout", target: "Receiver", method: "_on_timeout", flags: [], binds: [], unbinds: 0 });
        expect(node(after, "Timer").connections.map((c) => `${c.target}.${c.method}`)).not.toContain("Receiver._on_timeout");
      },
      disk: (text) => {
        expect(text).not.toContain('from="Timer" to="Receiver"');
        expect(text).toContain('[connection signal="timeout" from="Timer" to="World/Mover" method="_on_timeout"]');
      },
    });
    const missing = await rejected(session, "disconnect_signal", { source: "Timer", signal: "timeout", target: "Receiver", method: "_on_timeout" }, "not_found");
    expect((missing.data?.connections as Array<{ target: string }>).map((c) => c.target)).toContain("World/Mover");
  });

  it("refuses to remove a connection an instanced scene brings from its own file", async () => {
    await session.ok("open_scene", { path: scene });
    const err = await rejected(session, "disconnect_signal", { source: "Widget/Button", signal: "pressed", target: "Widget", method: "_on_pressed" }, "invalid_params");
    expect(err.data).toMatchObject({ defined_in: "res://node_fixture/widget.tscn", connection: { inherited: true, binds: ["inner"] } });
    // A connection from an editable instance child to this scene's nodes is saved in this scene.
    await editCycle(session, {
      scene,
      call: call("connect_signal", { source: "Widget/Button", signal: "pressed", target: "Receiver", method: "_on_timeout" }),
      disk: (text) => expect(text).toContain('[connection signal="pressed" from="Widget/Button" to="Receiver" method="_on_timeout"]'),
      restart: false,
    });
  });
});

describe("groups", () => {
  it("reports scene, instance, inherited and global groups", async () => {
    await session.ok("open_scene", { path: copyPath("level_groups.tscn") });
    expect(await session.ok("get_node_groups", { path: "World/Enemy" })).toMatchObject({
      path: "World/Enemy",
      groups: [
        { name: "enemies", source: "scene", global: false },
        { name: "mobs", source: "instance", global: false },
      ],
    });
    await session.ok("open_scene", { path: copyPath("boss_groups.tscn") });
    expect(await session.ok("get_node_groups", { path: "." })).toMatchObject({ groups: [{ name: "mobs", source: "inherited", global: false }] });
    await session.ok("open_scene", { path: copyPath("groups.tscn") });
    expect(await session.ok("get_node_groups", { path: "World/Mover" })).toMatchObject({ groups: [{ name: "movers", source: "scene", global: true }] });
    expect(await session.ok("get_node_groups", { path: "Other" })).toMatchObject({ groups: [] });
  });

  it("replaces the whole list, and adds and removes", async () => {
    const scene = copyPath("groups.tscn");
    await editCycle(session, {
      scene,
      call: call("set_node_groups", { path: "World/Mover", groups: ["walkers", "enemies"] }),
      live: (result, after) => {
        expect(result).toMatchObject({ added: ["enemies", "walkers"], removed: ["movers"], undo_action: "Set groups of World/Mover" });
        expect(node(after, "World/Mover").groups).toEqual(["enemies", "walkers"]);
      },
      disk: (text) => expect(nodeBlock(text, "Mover", "World")).toMatch(/groups=\["(walkers", "enemies|enemies", "walkers)"\]/),
    });
    await editCycle(session, {
      scene,
      call: call("set_node_groups", { path: "Other", add: ["solid"], remove: [] }),
      live: (result) => expect(result).toMatchObject({ added: ["solid"], removed: [], groups: [{ name: "solid", source: "scene" }] }),
      restart: false,
    });
    await editCycle(session, {
      scene,
      call: call("set_node_groups", { path: "World/Mover", remove: ["walkers"], add: ["movers"] }),
      live: (result, after) => {
        expect(result).toMatchObject({ added: ["movers"], removed: ["walkers"] });
        expect(node(after, "World/Mover").groups).toEqual(["enemies", "movers"]);
      },
      restart: false,
    });
    const nothing = await session.ok<Result>("set_node_groups", { path: "Other", add: ["solid"] });
    expect(nothing).toMatchObject({ added: [], removed: [], undo_action: null });
  });

  it("refuses invalid names and removing groups from an instance or base scene", async () => {
    await session.ok("open_scene", { path: copyPath("level_groups.tscn") });
    for (const bad of ["", " lead", "trail ", "_internal"]) {
      await rejected(session, "set_node_groups", { path: "World", add: [bad] }, "invalid_params");
    }
    const instance = await rejected(session, "set_node_groups", { path: "World/Enemy", remove: ["mobs"] }, "invalid_params");
    expect(instance.message).toContain("mobs");
    await rejected(session, "set_node_groups", { path: "World/Enemy", groups: ["enemies"] }, "invalid_params");
    await rejected(session, "set_node_groups", { path: "World", groups: ["a"], add: ["b"] }, "invalid_params");
    await rejected(session, "set_node_groups", { path: "World" }, "invalid_params");
    // Groups of this scene on an instance can be removed; the instance's own stay.
    const removed = await session.ok<Result>("set_node_groups", { path: "World/Enemy", remove: ["enemies"] });
    expect(removed).toMatchObject({ removed: ["enemies"], groups: [{ name: "mobs", source: "instance" }] });
    await session.ok("open_scene", { path: copyPath("boss_groups.tscn") });
    await rejected(session, "set_node_groups", { path: ".", remove: ["mobs"] }, "invalid_params");
  });

  it("finds the nodes in a group in tree order", async () => {
    await session.ok("open_scene", { path: copyPath("level_groups.tscn") });
    expect(await session.ok("find_nodes_in_group", { group: "mobs" })).toEqual({
      group: "mobs",
      nodes: [
        { path: "World/Enemy", name: "Enemy", type: "Node2D" },
        { path: "World/EditableEnemy", name: "EditableEnemy", type: "Node2D" },
      ],
      total: 2,
      truncated: false,
    });
    expect(await session.ok("find_nodes_in_group", { group: "mobs", limit: 1 })).toMatchObject({ total: 2, truncated: true, nodes: [{ path: "World/Enemy" }] });
    const none = await session.ok<{ nodes: unknown[]; known_groups: string[] }>("find_nodes_in_group", { group: "ghosts" });
    expect(none.nodes).toEqual([]);
    expect(none.known_groups).toEqual(expect.arrayContaining(["mobs", "players"]));
    expect((await session.fail("find_nodes_in_group", { group: "mobs", limit: 0 })).code).toBe("invalid_params");
  });
});

describe("editor selection", () => {
  it("selects, adds, inspects and clears without touching the history", async () => {
    const scene = copyPath("select.tscn");
    await session.ok("open_scene", { path: scene });
    const before = await dump(session);
    expect(await session.ok("clear_editor_selection")).toMatchObject({ cleared: expect.any(Number) });
    expect(await session.ok("get_editor_selection")).toEqual({ scene, nodes: [] });
    expect(await session.ok("select_nodes", { paths: ["World/Mover", "Timer"] })).toMatchObject({ selected: ["World/Mover", "Timer"], inspected: "World/Mover" });
    expect(await session.ok("get_editor_selection")).toEqual({
      scene,
      nodes: [
        { path: "World/Mover", name: "Mover", type: "Node3D" },
        { path: "Timer", name: "Timer", type: "Timer" },
      ],
    });
    expect(await session.ok("select_nodes", { paths: ["Other"], add: true, inspect: false })).toMatchObject({ selected: ["World/Mover", "Timer", "Other"], inspected: null });
    expect(await session.ok("select_nodes", { paths: ["Widget/Button"] })).toMatchObject({ selected: ["Widget/Button"], inspected: "Widget/Button" });
    expect(await session.ok("clear_editor_selection")).toEqual({ cleared: 1 });
    expect(await session.ok("get_editor_selection")).toEqual({ scene, nodes: [] });
    expect((await session.fail("select_nodes", { paths: ["Nope"] })).code).toBe("not_found");
    expect((await session.fail("select_nodes", { paths: [] })).code).toBe("invalid_params");
    const after = await dump(session);
    expect(after.history).toEqual(before.history);
    expect(after.unsaved).toBe(false);
  });
});
