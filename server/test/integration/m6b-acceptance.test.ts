// The M6b acceptance scenario: with the tools only, build a small level (a
// floor, two walls, a character body, a pickup area on its own layer, a
// navigation region with an enemy agent, footstep and pickup sounds on an
// SFX bus with a reverb), run it headless and show with the runtime tools
// that the character stands on the floor, the enemy reaches it around a
// wall, the sounds play, and the pickup fires when the character is moved
// onto it. In 3D, and in 2D with a smaller level.
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { addAudioFixture, gameCollision, nums, until } from "../helpers/systems-tools.js";

type Read = { properties: Record<string, { value: unknown }> };
type AudioState = { players: Array<{ path: string; playing: boolean; bus: string }>; buses: Array<{ name: string; effects: Array<{ class: string }> }> };

const PLAYER_3D = `extends CharacterBody3D


func _physics_process(delta: float) -> void:
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity += get_gravity() * delta
	move_and_slide()
`;

const PLAYER_2D = PLAYER_3D.replace("CharacterBody3D", "CharacterBody2D");

const ENEMY_3D = `extends CharacterBody3D

@export var speed: float = 4.0

var max_offset: float = 0.0
var arrived: bool = false


func _physics_process(_delta: float) -> void:
	var agent: NavigationAgent3D = $NavigationAgent3D
	var player: Node3D = get_node("../Player")
	if Engine.get_physics_frames() < 3:
		return
	if agent.target_position.distance_to(player.global_position) > 0.5:
		agent.target_position = player.global_position
	max_offset = maxf(max_offset, absf(global_position.z))
	if agent.is_navigation_finished():
		arrived = true
		velocity = Vector3.ZERO
		return
	var next: Vector3 = agent.get_next_path_position()
	next.y = global_position.y
	velocity = global_position.direction_to(next) * speed
	move_and_slide()
`;

const ENEMY_2D = `extends CharacterBody2D

@export var speed: float = 300.0

var max_offset: float = 0.0
var arrived: bool = false


func _physics_process(_delta: float) -> void:
	var agent: NavigationAgent2D = $NavigationAgent2D
	var player: Node2D = get_node("../Player")
	if Engine.get_physics_frames() < 3:
		return
	if agent.target_position.distance_to(player.global_position) > 4.0:
		agent.target_position = player.global_position
	max_offset = maxf(max_offset, -global_position.y)
	if agent.is_navigation_finished():
		arrived = true
		velocity = Vector2.ZERO
		return
	velocity = global_position.direction_to(agent.get_next_path_position()) * speed
	move_and_slide()
`;

const PICKUP = (dimension: "2D" | "3D"): string => `extends Area${dimension}

var picked: bool = false


func _ready() -> void:
	body_entered.connect(_on_body_entered)


func _on_body_entered(body: Node) -> void:
	if body.name == "Player":
		picked = true
		$PickupSound.play()
`;

describe("M6b acceptance", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({ mutate: (dir) => addAudioFixture(dir) });
    await session.ok("set_physics_layers", { names: { "3d_physics": { "1": "world", "2": "player", "3": "pickups", "4": "enemies" }, "2d_physics": { "1": "world", "2": "player", "3": "pickups" } } });
    await session.ok("add_audio_bus", { name: "SFX", effects: [{ effect: "reverb", preset: "room" }] });
  });

  afterEach(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
  });

  afterAll(async () => {
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("3D: floor, walls, character, pickup, enemy agent and sounds, built with tools and proven in the game", async () => {
    const scene = "res://m6b/level3d.tscn";
    await session.ok("create_script", { path: "res://m6b/player3d.gd", content: PLAYER_3D });
    await session.ok("create_script", { path: "res://m6b/enemy3d.gd", content: ENEMY_3D });
    await session.ok("create_script", { path: "res://m6b/pickup3d.gd", content: PICKUP("3D") });
    await session.ok("create_scene", { path: scene, root_type: "Node3D", root_name: "Level3D" });

    // Level geometry under the navigation region, so the region bakes from its children.
    await session.ok("setup_navigation_region", { name: "Region", agent_radius: 0.5, bake: false });
    for (const [name, size, position] of [
      ["Floor", [20, 0.2, 20], [0, 0, 0]],
      ["WallA", [1, 2, 8], [0, 1, 0]],
      ["WallB", [8, 2, 1], [4, 1, -7]],
    ] as const) {
      await session.ok("add_mesh_instance", { parent: "Region", name, primitive: "box", mesh_properties: { size }, position });
      await session.ok("add_node", { parent: `Region/${name}`, type: "StaticBody3D", name: "Body" });
      const shape = await session.ok<{ shape: { size: string } }>("setup_collision", { path: `Region/${name}/Body` });
      expect(nums(shape.shape.size)).toEqual([...size]);
    }
    const baked = await session.ok<{ regions: Array<{ polygons: number }> }>("bake_navigation_mesh", {});
    expect(baked.regions[0]?.polygons).toBeGreaterThan(4);

    // The character.
    await session.ok("add_node", { parent: ".", type: "Node3D", name: "Player", properties: { position: [6, 1.2, 0] }, script: undefined });
    await session.ok("setup_physics_body", { path: "Player", type: "character" });
    await session.ok("attach_script", { path: "Player", script: "res://m6b/player3d.gd" });
    await session.ok("add_mesh_instance", { parent: "Player", name: "Mesh", primitive: "capsule", mesh_properties: { radius: 0.4, height: 1.8 } });
    await session.ok("setup_collision", { path: "Player", shape: "capsule" });
    // The character scans the pickups and the enemies too, so every named layer is used.
    await session.ok("set_physics_layers", { path: "Player", layer: ["player"], mask: ["world", "pickups", "enemies"] });
    await session.ok("add_audio_player", { parent: "Player", name: "Footsteps", stream: { playlist: ["res://audio/step.wav", "res://audio/step2.wav"], loop: true }, bus: "SFX", autoplay: true });

    // The pickup on its own layer.
    await session.ok("add_node", { parent: ".", type: "Area3D", name: "Pickup", properties: { position: [6, 1, 6] }, script: "res://m6b/pickup3d.gd" });
    await session.ok("setup_collision", { path: "Pickup", shape: "sphere", radius: 0.75 });
    await session.ok("set_physics_layers", { path: "Pickup", layer: ["pickups"], mask: ["player"] });
    await session.ok("add_audio_player", { parent: "Pickup", name: "PickupSound", stream: "res://audio/pickup.wav", bus: "SFX" });

    // The enemy with a navigation agent, on the other side of WallA.
    await session.ok("add_node", { parent: ".", type: "CharacterBody3D", name: "Enemy", properties: { position: [-6, 1, 0] }, script: "res://m6b/enemy3d.gd" });
    await session.ok("setup_collision", { path: "Enemy", shape: "capsule", radius: 0.3, height: 1.8 });
    await session.ok("set_physics_layers", { path: "Enemy", layer: ["enemies"], mask: ["world"] });
    // Path points lie on the navigation mesh, 0.6 below the body's origin:
    // path_desired_distance has to be larger than that or the first point is never reached.
    const agent = await session.ok<{ warnings: string[] }>("setup_navigation_agent", { parent: "Enemy", radius: 0.5, max_speed: 4, path_desired_distance: 1, target_desired_distance: 1.5 });
    expect(agent.warnings).toEqual([]);

    const nav = await session.ok<{ problems: unknown[] }>("get_navigation_info", {});
    expect(nav.problems).toEqual([]);
    const layers = await session.ok<{ problems: unknown[] }>("get_physics_layers", { dimension: "3d" });
    expect(layers.problems).toEqual([]);
    const collisions = await session.ok<{ problems: unknown[] }>("get_collision_info", {});
    expect(collisions.problems).toEqual([]);
    expect((await session.ok<{ problems: unknown[] }>("get_audio_info", {})).problems).toEqual([]);
    await session.ok("save_scene");

    await playGame(session, scene);
    // The character stands on the floor.
    const standing = await until("the character to stand on the floor", async () => {
      const player = await gameCollision(session, "Player");
      return player.on_floor ? player : undefined;
    });
    expect(nums(standing.position)[1]).toBeCloseTo(1.0, 1);
    // The enemy goes around WallA and reaches the character.
    const enemy = await until("the enemy to reach the character", async () => {
      const read = await session.ok<Read>("get_game_node_properties", { path: "Enemy", names: ["arrived", "max_offset", "global_position"] });
      return read.properties.arrived?.value === true ? read : undefined;
    }, 30_000);
    expect(enemy.properties.max_offset?.value as number).toBeGreaterThan(4);
    const enemyAt = nums(enemy.properties.global_position?.value);
    expect(Math.hypot((enemyAt[0] as number) - 6, enemyAt[2] as number)).toBeLessThan(2);
    // The footsteps play on SFX, which has its reverb in the game.
    const audio = await session.ok<AudioState>("get_audio_info", { game: true });
    expect(audio.players.find((p) => p.path === "Player/Footsteps")).toMatchObject({ playing: true, bus: "SFX" });
    expect(audio.buses.find((b) => b.name === "SFX")?.effects).toEqual([expect.objectContaining({ class: "AudioEffectReverb" })]);
    // Moving the character onto the pickup fires it and plays its sound.
    await session.ok("set_game_node_property", { path: "Player", property: "global_position", value: [6, 1, 6] });
    await until("the pickup to fire", async () => {
      const read = await session.ok<Read>("get_game_node_properties", { path: "Pickup", names: ["picked"] });
      return read.properties.picked?.value === true ? true : undefined;
    });
    expect((await gameCollision(session, "Pickup")).overlapping_bodies).toEqual(["Player"]);
    const after = await session.ok<AudioState>("get_audio_info", { game: true });
    expect(after.players.find((p) => p.path === "Pickup/PickupSound")).toMatchObject({ playing: true, bus: "SFX" });
  });

  it("2D: a smaller level with a flying enemy that goes over a pillar", async () => {
    const scene = "res://m6b/level2d.tscn";
    await session.ok("create_script", { path: "res://m6b/player2d.gd", content: PLAYER_2D });
    await session.ok("create_script", { path: "res://m6b/enemy2d.gd", content: ENEMY_2D });
    await session.ok("create_script", { path: "res://m6b/pickup2d.gd", content: PICKUP("2D") });
    await session.ok("create_scene", { path: scene, root_type: "Node2D", root_name: "Level2D" });

    // Ground (outside the region) and a pillar inside the region's air space.
    await session.ok("add_node", { parent: ".", type: "StaticBody2D", name: "Ground", properties: { position: [0, 10] } });
    await session.ok("add_node", { parent: "Ground", type: "ColorRect", name: "Look", properties: { offset_left: -300, offset_top: -10, offset_right: 300, offset_bottom: 10 } });
    await session.ok("setup_collision", { path: "Ground" });
    await session.ok("setup_navigation_region", { name: "Region", outline: [[-300, -250], [300, -250], [300, -2], [-300, -2]], bake: false });
    await session.ok("add_node", { parent: "Region", type: "StaticBody2D", name: "Pillar", properties: { position: [0, -75] } });
    await session.ok("setup_collision", { path: "Region/Pillar", size: [20, 150] });
    const baked = await session.ok<{ regions: Array<{ polygons: number }> }>("bake_navigation_mesh", {});
    expect(baked.regions[0]?.polygons).toBeGreaterThan(1);

    await session.ok("add_node", { parent: ".", type: "CharacterBody2D", name: "Player", properties: { position: [200, -40] }, script: "res://m6b/player2d.gd" });
    await session.ok("setup_collision", { path: "Player", shape: "capsule", radius: 10, height: 40 });
    await session.ok("set_physics_layers", { path: "Player", layer: ["player"], mask: ["world"] });
    await session.ok("add_audio_player", { parent: "Player", name: "Footsteps", stream: { playlist: ["res://audio/step.wav"], loop: true }, bus: "SFX", autoplay: true });

    await session.ok("add_node", { parent: ".", type: "Area2D", name: "Pickup", properties: { position: [100, -20] }, script: "res://m6b/pickup2d.gd" });
    await session.ok("setup_collision", { path: "Pickup", shape: "circle", radius: 16 });
    await session.ok("set_physics_layers", { path: "Pickup", layer: ["pickups"], mask: ["player"] });
    await session.ok("add_audio_player", { parent: "Pickup", name: "PickupSound", stream: "res://audio/pickup.wav", bus: "SFX" });

    await session.ok("add_node", { parent: ".", type: "CharacterBody2D", name: "Enemy", properties: { position: [-200, -30] }, script: "res://m6b/enemy2d.gd" });
    await session.ok("setup_navigation_agent", { parent: "Enemy", radius: 10, max_speed: 300, path_desired_distance: 8, target_desired_distance: 24 });
    expect((await session.ok<{ problems: unknown[] }>("get_navigation_info", {})).problems).toEqual([]);
    await session.ok("save_scene");

    await playGame(session, scene);
    const standing = await until("the character to stand on the ground", async () => {
      const player = await gameCollision(session, "Player");
      return player.on_floor ? player : undefined;
    });
    expect(nums(standing.position)[1]).toBeCloseTo(-20, 0);
    const enemy = await until("the enemy to reach the character", async () => {
      const read = await session.ok<Read>("get_game_node_properties", { path: "Enemy", names: ["arrived", "max_offset"] });
      return read.properties.arrived?.value === true ? read : undefined;
    }, 30_000);
    expect(enemy.properties.max_offset?.value as number).toBeGreaterThan(150);
    const audio = await session.ok<AudioState>("get_audio_info", { game: true });
    expect(audio.players.find((p) => p.path === "Player/Footsteps")).toMatchObject({ playing: true, bus: "SFX" });
    await session.ok("set_game_node_property", { path: "Player", property: "global_position", value: [100, -20] });
    await until("the pickup to fire", async () => {
      const read = await session.ok<Read>("get_game_node_properties", { path: "Pickup", names: ["picked"] });
      return read.properties.picked?.value === true ? true : undefined;
    });
    const after = await session.ok<AudioState>("get_audio_info", { game: true });
    expect(after.players.find((p) => p.path === "Pickup/PickupSound")).toMatchObject({ playing: true, bus: "SFX" });
  });
});
