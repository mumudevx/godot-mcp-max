// The M7a acceptance scenario: with the tools only, build a 2D platformer
// screen (a TileSet made from one PNG, a level painted with it that has
// collision, a character) and a themed HUD (a panel with a label and a
// button, and a virtual joystick), run it headless, move the character with
// the joystick (a mouse drag through the input tools) and check the HUD text
// with assert_screen_text.
import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { RUNTIME_ALLOWED_ERRORS, playGame, startRuntimeSession } from "../helpers/runtime-tools.js";
import { gameCollision, nums, until } from "../helpers/systems-tools.js";
import { tilesPng } from "../helpers/twod-tools.js";

const PLAYER = `extends CharacterBody2D

@export var speed: float = 160.0


func _physics_process(delta: float) -> void:
	velocity.x = Input.get_axis("ui_left", "ui_right") * speed
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity += get_gravity() * delta
	move_and_slide()
`;

const SCENE = "res://m7a/level.tscn";
const PNG = "res://m7a/tiles.png";

describe("M7a acceptance", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startRuntimeSession({
      mutate: (dir) => {
        fs.mkdirSync(path.join(dir, "m7a"), { recursive: true });
        fs.writeFileSync(path.join(dir, "m7a", "tiles.png"), tilesPng());
      },
    });
    await session.ok("wait_for_import", {});
  });

  afterAll(async () => {
    if (session?.editor.running) await session.raw("stop_scene");
    await session?.stop(RUNTIME_ALLOWED_ERRORS);
  });

  it("builds a tiled level with a character and a themed HUD with a joystick; the joystick moves the character", async () => {
    await session.ok("create_script", { path: "res://m7a/player.gd", content: PLAYER });
    await session.ok("create_scene", { path: SCENE, root_type: "Node2D", root_name: "Level" });

    // A TileSet from the PNG (one tile per opaque 16 x 16 cell), every tile solid, saved to its own file.
    await session.ok("add_node", { parent: ".", type: "TileMapLayer", name: "Ground" });
    const tileset = await session.ok<{ created: boolean; tile_set: { path: string; sources: Array<{ tiles_total: number }> } }>("tilemap_setup_tileset", {
      path: "Ground",
      save_as: "res://m7a/tiles.tres",
      tile_size: [16, 16],
      add_atlas: { texture: PNG },
      physics: { collision_layer: [1], collision_tiles: "all" },
    });
    expect(tileset).toMatchObject({ created: true, tile_set: { path: "res://m7a/tiles.tres", sources: [{ tiles_total: 6 }] } });

    // A floor of 60 tiles with a wall at each end, painted in three calls.
    await session.ok("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 20], to: [59, 20] }, tile: { atlas: [0, 0] } });
    await session.ok("tilemap_fill_rect", { path: "Ground", rect: { from: [0, 14], to: [0, 19] }, tile: { atlas: [1, 0] } });
    await session.ok("tilemap_set_cell", { path: "Ground", cells: [{ cell: [59, 19], tile: { atlas: [1, 1] } }, { cell: [59, 18], tile: { atlas: [0, 1] } }] });
    const info = await session.ok<{ used_cells: number }>("tilemap_get_info", { path: "Ground" });
    expect(info.used_cells).toBe(68);
    const collision = await session.ok<{ tile_layers: Array<{ physics_layers: Array<{ cells_with_collision: number }> }> }>("get_collision_info", {});
    expect(collision.tile_layers[0]?.physics_layers[0]?.cells_with_collision).toBe(68);

    // The character.
    await session.ok("add_node", { parent: ".", type: "CharacterBody2D", name: "Player", properties: { position: [200, 280] }, script: "res://m7a/player.gd" });
    await session.ok("setup_collision", { path: "Player", shape: "rectangle", size: [12, 12] });

    // The HUD: a themed panel with a label and a button, and a joystick, on a CanvasLayer.
    await session.ok("add_node", { parent: ".", type: "CanvasLayer", name: "HUD" });
    await session.ok("add_node", { parent: "HUD", type: "Panel", name: "Panel" });
    await session.ok("setup_control", { path: "HUD/Panel", preset: "top_left", margin: 16, size: [220, 110] });
    await session.ok("add_node", { parent: "HUD/Panel", type: "VBoxContainer", name: "Box" });
    await session.ok("setup_control", { path: "HUD/Panel/Box", preset: "full_rect", margin: 12, container: { separation: 10 } });
    await session.ok("add_node", { parent: "HUD/Panel/Box", type: "Label", name: "Coins", properties: { text: "Coins: 0" } });
    await session.ok("add_node", { parent: "HUD/Panel/Box", type: "Button", name: "Pause", properties: { text: "Pause" } });
    const theme = await session.ok<{ created: boolean; assigned_to: string }>("create_theme", {
      path: "res://m7a/hud_theme.tres",
      preset: "dark",
      base_font_size: 18,
      colors: { Label: { font_color: "#ffd54f" } },
      assign_to: "HUD/Panel",
    });
    expect(theme).toMatchObject({ created: true, assigned_to: "HUD/Panel" });
    const coins = await session.ok<{ items: Array<{ name: string; value: string; source: string }> }>("get_theme_info", { path: "HUD/Panel/Box/Coins", kind: "colors" });
    expect(coins.items.find((i) => i.name === "font_color")).toMatchObject({ value: "Color(1, 0.8352941, 0.30980393, 1)", source: "theme res://m7a/hud_theme.tres on HUD/Panel" });
    const stick = await session.ok<{ path: string; implementation: string; center: string; radius: number }>("add_virtual_joystick", { parent: "HUD", implementation: "script", size: 160, script_path: "res://m7a/virtual_joystick.gd" });
    expect(stick).toMatchObject({ path: "HUD/VirtualJoystick", implementation: "script", radius: 80 });
    expect(nums(stick.center)).toEqual([112, 608]);
    await session.ok("save_scene");

    await playGame(session, SCENE);
    const landed = await until("the character to land on the tiles", async () => {
      const state = await gameCollision(session, "Player");
      return state.on_floor ? state : undefined;
    });
    expect(nums(landed.position)[1]).toBeCloseTo(314, 0);

    // The running game lists the tile layer and counts it on its physics layer.
    type TileLayerState = { path: string; layer: number[]; physics_layers: Array<{ cells_with_collision: number }> };
    const gameCollisions = await session.ok<{ tile_layers: TileLayerState[]; nodes: Array<{ path: string }> }>("get_collision_info", { game: true });
    expect(gameCollisions.tile_layers).toEqual([
      expect.objectContaining({
        path: "Ground",
        class: "TileMapLayer",
        collision_enabled: true,
        tile_set: "res://m7a/tiles.tres",
        layer: [1],
        physics_layers: [expect.objectContaining({ index: 0, layer: [1], cells_with_collision: 68 })],
        cells_with_collision: 68,
        used_cells: 68,
      }),
    ]);
    expect(gameCollisions.nodes.map((n) => n.path)).toContain("Player");
    const onlyGround = await session.ok<{ tile_layers: TileLayerState[]; nodes: unknown[] }>("get_collision_info", { game: true, path: "Ground" });
    expect(onlyGround.tile_layers.map((l) => l.path)).toEqual(["Ground"]);
    expect(onlyGround.nodes).toEqual([]);
    const gameLayers = await session.ok<{ "2d": Array<{ layer: number; on: string[]; scanned_by: string[] }>; game: boolean }>("get_physics_layers", { game: true, dimension: "2d" });
    expect(gameLayers.game).toBe(true);
    expect(gameLayers["2d"].find((l) => l.layer === 1)?.on).toEqual(expect.arrayContaining(["Ground", "Player"]));
    expect(gameLayers["2d"].find((l) => l.layer === 1)?.scanned_by).toEqual(expect.arrayContaining(["Player"]));
    expect((await session.fail("get_physics_layers", { game: true, include_navigation: true })).code).toBe("invalid_params");
    const startX = nums(landed.position)[0] as number;

    const hud = await session.ok<{ passed: boolean; matches: Array<{ path: string }> }>("assert_screen_text", { text: "Coins: 0", exact: true });
    expect(hud).toMatchObject({ passed: true });
    expect(hud.matches[0]?.path).toMatch(/HUD\/Panel\/Box\/Coins$/);
    expect((await session.ok<{ passed: boolean }>("assert_screen_text", { text: "Pause" })).passed).toBe(true);

    // Drag the stick to the right: the character walks right while it is held, and stops after.
    // The stick is anchored to the bottom-left corner of the window: read where it is in the game.
    const placed = await session.ok<{ properties: Record<string, { value: unknown }> }>("get_game_node_properties", { path: "HUD/VirtualJoystick", names: ["global_position", "size"] });
    const corner = nums(placed.properties.global_position?.value);
    const size = nums(placed.properties.size?.value);
    expect(size).toEqual([160, 160]);
    const center = [(corner[0] as number) + 80, (corner[1] as number) + 80];
    expect(center[0]).toBe(112);
    await session.ok("simulate_mouse_move", { position: center });
    await session.ok("simulate_mouse_click", { position: center, action: "press" });
    await session.ok("simulate_mouse_move", { position: [(center[0] as number) + 70, center[1]], steps: 4 });
    const moved = await until("the character to walk right", async () => {
      const state = await gameCollision(session, "Player");
      return (nums(state.position)[0] as number) > startX + 40 ? state : undefined;
    });
    expect(moved.on_floor).toBe(true);
    await session.ok("simulate_mouse_click", { position: [(center[0] as number) + 70, center[1]], action: "release" });
    const stopped = await until("the character to stop", async () => {
      const a = nums((await gameCollision(session, "Player")).position)[0] as number;
      const b = nums((await gameCollision(session, "Player")).position)[0] as number;
      return a === b ? b : undefined;
    });
    expect(stopped).toBeGreaterThan(startX + 40);
    // Then to the left, past the start.
    await session.ok("simulate_mouse_click", { position: center, action: "press" });
    await session.ok("simulate_mouse_move", { position: [(center[0] as number) - 70, center[1]], steps: 4 });
    await until("the character to walk back left", async () => {
      const x = nums((await gameCollision(session, "Player")).position)[0] as number;
      return x < startX ? x : undefined;
    });
    await session.ok("simulate_mouse_click", { position: [(center[0] as number) - 70, center[1]], action: "release" });
    expect((await session.ok<{ passed: boolean }>("assert_screen_text", { text: "Coins: 0", exact: true })).passed).toBe(true);
    await session.raw("stop_scene");
  });
});
