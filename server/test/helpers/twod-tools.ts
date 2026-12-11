import fs from "node:fs";
import path from "node:path";
import { REPO_ROOT } from "./paths.js";
import { rgbaPng } from "./asset-files.js";

/** Fixtures and helpers of the TileMap and UI tests. */

export const TILEMAP_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "tilemap");
export const UI_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "ui");

export const LEVEL = "res://tilemap/level.tscn";
export const TILES = "res://tilemap/tiles.tres";
export const TILES_PNG = "res://tilemap/tiles.png";
export const TERRAIN_PNG = "res://tilemap/terrain.png";
export const HUD = "res://ui/hud.tscn";
export const THEME = "res://ui/theme.tres";

/** Colours of the tiles atlas (16 px tiles, 4 x 2); null is a fully transparent tile. */
export const TILE_COLORS: Array<Array<[number, number, number] | null>> = [
  [[230, 40, 40], [40, 200, 60], [40, 80, 230], null],
  [[240, 220, 40], [220, 40, 220], null, [40, 220, 220]],
];

/** The tiles atlas: 64 x 32, each 16 px tile one colour with a darker 1 px frame. */
export function tilesPng(): Buffer {
  return rgbaPng(64, 32, (x, y) => {
    const colour = TILE_COLORS[Math.floor(y / 16)]?.[Math.floor(x / 16)] ?? null;
    if (!colour) return [0, 0, 0, 0];
    const edge = x % 16 === 0 || y % 16 === 0 || x % 16 === 15 || y % 16 === 15;
    return edge ? [Math.floor(colour[0] / 2), Math.floor(colour[1] / 2), Math.floor(colour[2] / 2), 255] : [...colour, 255];
  });
}

/**
 * The terrain atlas: 64 x 64, 16 tiles of 16 px for a match_sides terrain.
 * Tile i (atlas [i % 4, floor(i / 4)]) connects right (1), bottom (2), left
 * (4) and top (8) by the bits of i; a lighter bar is drawn towards each
 * connected side.
 */
export function terrainPng(): Buffer {
  return rgbaPng(64, 64, (x, y) => {
    const i = Math.floor(y / 16) * 4 + Math.floor(x / 16);
    const lx = x % 16;
    const ly = y % 16;
    const centre = lx >= 5 && lx <= 10 && ly >= 5 && ly <= 10;
    const right = i & 1 && lx > 10 && ly >= 5 && ly <= 10;
    const bottom = i & 2 && ly > 10 && lx >= 5 && lx <= 10;
    const left = i & 4 && lx < 5 && ly >= 5 && ly <= 10;
    const top = i & 8 && ly < 5 && lx >= 5 && lx <= 10;
    if (centre || right || bottom || left || top) return [150, 110, 60, 255];
    return [60 + i * 8, 60 + i * 8, 60 + i * 8, 255];
  });
}

export function addTilemapFixture(dir: string): void {
  const target = path.join(dir, "tilemap");
  fs.cpSync(TILEMAP_FIXTURE, target, { recursive: true });
  fs.writeFileSync(path.join(target, "tiles.png"), tilesPng());
  fs.writeFileSync(path.join(target, "terrain.png"), terrainPng());
}

export const STICK = "res://ui/stick.tscn";
export const FONT = "res://ui/font.tres";
export const ICON_PNG = "res://ui/icon.png";

export function addUiFixture(dir: string): void {
  const target = path.join(dir, "ui");
  fs.cpSync(UI_FIXTURE, target, { recursive: true });
  fs.writeFileSync(path.join(target, "icon.png"), rgbaPng(8, 8, () => [255, 200, 0, 255]));
}
