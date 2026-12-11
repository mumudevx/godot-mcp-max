// What the physics tools make behaves in a running (headless) game, driven
// by physics ticks: a rigid body falls and rests on a floor, falls through
// when the layers do not match, an area reports it, a ray hits and loses the
// hit when its mask changes, and a converted body falls with its signal
// connections still working.
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { addPhysicsFixture, gameCollision, nums, physicsCopy, until } from "../helpers/systems-tools.js";

const DROP = physicsCopy("drop3d.tscn");
const CONVERT = physicsCopy("convert_run.tscn");
const WRAP = physicsCopy("wrap_run.tscn");
const QUIET = physicsCopy("quiet.tscn");

describe("physics at runtime", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({ mutate: (dir) => addPhysicsFixture(dir, { "convert_run.tscn": "world3d", "wrap_run.tscn": "wrap3d" }) });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("builds a level with the tools; the crate falls and rests on the floor, the area sees it, the ray hits the floor", async () => {
    await session.ok("open_scene", { path: DROP });
    await session.ok("setup_physics_body", { path: "Floor", type: "static" });
    await session.ok("setup_collision", { path: "Floor" });
    await session.ok("setup_physics_body", { path: "Crate", type: "rigid", mass: 2 });
    await session.ok("setup_collision", { path: "Crate" });
    await session.ok("setup_physics_body", { path: "Sensor", type: "area" });
    await session.ok("setup_collision", { path: "Sensor", shape: "sphere" });
    await session.ok("add_raycast", { parent: ".", name: "Probe", position: [3, 2, 0], target: [0, -3, 0] });
    await session.ok("save_scene");
    await playGame(session, DROP);

    const rested = await until("the crate to rest on the floor", async () => {
      const crate = await gameCollision(session, "Crate");
      const y = nums(crate.position)[1] as number;
      const speed = Math.hypot(...nums(crate.linear_velocity));
      return Math.abs(y - 0.6) < 0.05 && speed < 0.05 ? crate : undefined;
    });
    expect(rested.class).toBe("RigidBody3D");
    const sensor = await gameCollision(session, "Sensor");
    expect(sensor.overlapping_bodies).toEqual(["Crate"]);
    const probe = await gameCollision(session, "Probe");
    expect(probe).toMatchObject({ is_colliding: true, collider: "Floor" });
    const point = nums(probe.point);
    expect(point[0]).toBeCloseTo(3, 3);
    expect(point[1]).toBeCloseTo(0.1, 2);
    expect(nums(probe.normal)).toEqual([0, 1, 0]);
    // The ray loses the hit when its mask no longer has the floor's layer.
    await session.ok("set_game_node_property", { path: "Probe", property: "collision_mask", value: 2 });
    expect(await gameCollision(session, "Probe")).toMatchObject({ is_colliding: false });
  });

  it("the crate falls through the floor when the layers do not match", async () => {
    await session.ok("open_scene", { path: DROP });
    const set = await session.ok<{ nodes: Array<{ mask: number[] }> }>("set_physics_layers", { path: "Crate", layer: [2], mask: [2] });
    expect(set.nodes[0]?.mask).toEqual([2]);
    await session.ok("save_scene");
    await playGame(session, DROP);
    await until("the crate to fall through the floor", async () => {
      const crate = await gameCollision(session, "Crate");
      return (nums(crate.position)[1] as number) < -3 ? crate : undefined;
    });
    // The area still sees bodies on layer 1 only; the crate is on 2 now.
    expect((await gameCollision(session, "Sensor")).overlapping_bodies).toEqual([]);
  });

  it("a static body converted to rigid falls and its connections still fire", async () => {
    await session.ok("open_scene", { path: CONVERT });
    const converted = await session.ok<{ class: string }>("setup_physics_body", { path: "Box", type: "rigid" });
    expect(converted.class).toBe("RigidBody3D");
    await session.ok("save_scene");
    await playGame(session, CONVERT);
    const start = nums((await gameCollision(session, "Box")).position)[1] as number;
    await until("the box to fall", async () => {
      const box = await gameCollision(session, "Box");
      return (nums(box.position)[1] as number) < start - 1 ? box : undefined;
    });
    const box = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "Box", names: ["ticks"] });
    expect(box.properties.ticks?.value as number).toBeGreaterThan(0);
    const root = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: ".", names: ["box_ready"] });
    expect(root.properties.box_ready?.value).toBe(true);
  });

  it("a mesh wrapped in a rigid body falls and rests on the floor, still drawn by its mesh, its script connection still firing", async () => {
    await session.ok("open_scene", { path: WRAP });
    const wrapped = await session.ok<{ wrapped: { visual: string } }>("setup_physics_body", { path: "Crate", type: "rigid" });
    expect(wrapped.wrapped.visual).toBe("Crate/MeshInstance3D");
    await session.ok("save_scene");
    await playGame(session, WRAP);
    await until("the wrapped crate to rest on the floor", async () => {
      const crate = await gameCollision(session, "Crate");
      const y = nums(crate.position)[1] as number;
      const speed = Math.hypot(...nums(crate.linear_velocity));
      return crate.class === "RigidBody3D" && Math.abs(y - 0.6) < 0.05 && speed < 0.05 ? crate : undefined;
    });
    type Read = { type: string; properties: Record<string, { value: unknown }> };
    const visual = await session.ok<Read>("get_game_node_properties", { path: "Crate/MeshInstance3D", names: ["mesh", "visible", "ticks", "scale"] });
    expect(visual.type).toBe("MeshInstance3D");
    expect(visual.properties.mesh?.value).not.toBeNull();
    expect(visual.properties.visible?.value).toBe(true);
    expect(nums(visual.properties.scale?.value)).toEqual([2, 1, 0.5]);
    expect(visual.properties.ticks?.value as number).toBeGreaterThan(0);
    const visible = await session.ok<{ returned: boolean }>("execute_game_script", { code: "return tree.current_scene.get_node(\"Crate/MeshInstance3D\").is_visible_in_tree()" });
    expect(visible.returned).toBe(true);
  });

  it("reading bodies, areas, rays, shape casts, agents and players whose features are off logs no engine error, in 2D and 3D", async () => {
    const start = (await session.ok<{ next: number }>("get_output_log", { limit: 1 })).next;
    await playGame(session, QUIET);
    const read = async (): Promise<void> => {
      await session.ok("get_navigation_info", { game: true, from: [0, 0, 0], to: [1, 0, 0] });
      await session.ok("get_navigation_info", { game: true, from: [0, 0], to: [10, 0] });
      const state = await session.ok<{ nodes: Array<Record<string, unknown>> }>("get_collision_info", { game: true });
      const byPath = (p: string): Record<string, unknown> | undefined => state.nodes.find((n) => n.path === p);
      expect(byPath("Three/Rigid3")).toMatchObject({ contact_monitor: false, contacts: null });
      expect(byPath("Two/Rigid2")).toMatchObject({ contact_monitor: false, contacts: null });
      expect(byPath("Three/Area3")).toMatchObject({ monitoring: false, overlapping_bodies: [] });
      expect(byPath("Two/Area2")).toMatchObject({ monitoring: false, overlapping_bodies: [] });
      expect(byPath("Three/Ray3")).toMatchObject({ enabled: false, is_colliding: false });
      expect(byPath("Two/Cast2")).toMatchObject({ enabled: false, collisions: [] });
      expect(byPath("Three/Cast3")).toMatchObject({ enabled: false, collisions: [] });
      const audio = await session.ok<{ players: Array<{ path: string; playing: boolean; stream: unknown }> }>("get_audio_info", { game: true });
      expect(audio.players.map((p) => [p.path, p.playing, p.stream])).toEqual([
        ["Three/Sound3", false, null],
        ["Two/Sound2", false, null],
        ["Sound", false, null],
      ]);
    };
    await read();
    await session.ok("execute_game_script", { code: "for i in 10:\n\tawait tree.physics_frame" });
    await read();
    // Errors from the game reach the editor through the debugger; give them time.
    await session.ok("execute_game_script", { code: "for i in 30:\n\tawait tree.process_frame" });
    const errors = await session.ok<{ errors: Array<{ text: string; source: string }> }>("get_editor_errors", { since: start, include_warnings: false });
    // The runtime fixture's main scene raises one known error on purpose; a
    // late copy of it from an earlier game may arrive here.
    expect(errors.errors.filter((e) => !RUNTIME_ALLOWED_ERRORS.some((re) => re.test(e.text)))).toEqual([]);
  });
});
