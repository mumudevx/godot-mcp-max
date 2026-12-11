import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, rejected, reopenClean } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { TILES, startVisualSession, vis, type VisualEdit } from "../helpers/visual-tools.js";

interface GridResult extends VisualEdit {
  path: string;
  created: boolean;
  mesh_library: { class: string; path?: string } | null;
  cell_size: string;
  cells_set: number;
  cells_cleared: number;
  used_cells: number;
}

interface GridInfo {
  path: string;
  mesh_library: { class: string; path?: string } | null;
  items: Array<{ id: number; name: string | null; count: number }>;
  cell_size: string;
  used_cells: number;
  bounds: { from: number[]; to: number[] } | null;
  cells: Array<{ position: number[]; item: number; name?: string; orientation: number }>;
  matching_cells: number;
  truncated: boolean;
}

const GRID = vis("grid.tscn");

describe("GridMap tools", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startVisualSession({ "grid.tscn": "world" });
  });

  afterAll(async () => {
    await session?.stop();
  });

  it("creates a GridMap with a library, cells by id and name, an orientation and a fill box, as one undo step", async () => {
    await editCycle<GridResult>(session, {
      scene: GRID,
      call: () =>
        session.ok<GridResult>("add_gridmap", {
          name: "Level",
          mesh_library: TILES,
          cell_size: [2, 1, 2],
          fill: [{ from: [0, 0, 0], to: [3, 0, 2], item: "Block" }],
          cells: [
            { position: [1, 1, 1], item: 1 },
            { position: [2, 1, 1], item: "Ramp", orientation: [0, 90, 0] },
            { position: [0, 0, 0], item: null },
          ],
        }),
      live: (result) => {
        expect(result).toMatchObject({ path: "Level", created: true, mesh_library: { class: "MeshLibrary", path: TILES }, cell_size: "Vector3(2, 1, 2)", cells_set: 13, cells_cleared: 0, used_cells: 13 });
      },
      disk: (text) => {
        expect(nodeBlock(text, "Level", ".")).toMatch(/mesh_library = ExtResource\("\w+"\)/);
        expect(nodeBlock(text, "Level", ".")).toContain("data = {");
      },
      fresh: async () => {
        const info = await session.ok<GridInfo>("get_gridmap_info", { path: "Level" });
        expect(info.used_cells).toBe(13);
      },
    });
    const info = await session.ok<GridInfo>("get_gridmap_info", { path: "Level" });
    expect(info).toMatchObject({ used_cells: 13, bounds: { from: [0, 0, 0], to: [3, 1, 2] }, truncated: false, matching_cells: 13 });
    expect(info.items).toEqual([
      { id: 0, name: "Block", count: 11 },
      { id: 1, name: "Pillar", count: 1 },
      { id: 2, name: "Ramp", count: 1 },
    ]);
    const ramp = info.cells.find((c) => c.name === "Ramp");
    expect(ramp?.position).toEqual([2, 1, 1]);
    expect(ramp?.orientation).not.toBe(0);
    expect(info.cells[0]?.position).toEqual([1, 0, 0]);
  });

  it("lists cells in a region with a limit", async () => {
    await session.ok("open_scene", { path: GRID });
    const info = await session.ok<GridInfo>("get_gridmap_info", { path: "Level", region: { from: [0, 0, 0], to: [1, 0, 2] }, limit: 2 });
    expect(info.matching_cells).toBe(5);
    expect(info.cells).toHaveLength(2);
    expect(info.truncated).toBe(true);
    expect(info.used_cells).toBe(13);
    const none = await session.ok<GridInfo>("get_gridmap_info", { path: "Level", limit: 0 });
    expect(none).toMatchObject({ cells: [], truncated: true });
  });

  it("edits cells of an existing GridMap as one undo step that restores every cell, and clear empties it", async () => {
    await editCycle<GridResult>(session, {
      scene: GRID,
      call: () =>
        session.ok<GridResult>("add_gridmap", {
          path: "Level",
          cells: [
            { position: [1, 0, 0], item: null },
            { position: [1, 1, 1], item: "Block", orientation: 10 },
            { position: [9, 9, 9], item: "Pillar" },
          ],
        }),
      live: (result) => {
        expect(result).toMatchObject({ created: false, cells_set: 2, cells_cleared: 1, used_cells: 13, undo_action: "Edit GridMap Level" });
      },
      restart: false,
    });
    await editCycle<GridResult>(session, {
      scene: GRID,
      call: () => session.ok<GridResult>("add_gridmap", { path: "Level", clear: true, cells: [{ position: [0, 0, 0], item: 0 }] }),
      live: (result) => expect(result).toMatchObject({ cells_set: 1, cells_cleared: 13, used_cells: 1 }),
      restart: false,
    });
    const before = await dump(session);
    const same = await session.ok<GridResult>("add_gridmap", { path: "Level", cells: [{ position: [0, 0, 0], item: "Block" }] });
    expect(same).toMatchObject({ cells_set: 0, undo_action: null });
    expect((await dump(session)).history).toEqual(before.history);
    await reopenClean(session, GRID);
  });

  it("refuses unknown items with the library's items, bad cells and non-GridMap nodes, changing nothing", async () => {
    await session.ok("open_scene", { path: GRID });
    const unknown = await rejected(session, "add_gridmap", { path: "Level", cells: [{ position: [5, 5, 5], item: "Block" }, { position: [6, 6, 6], item: "Lava" }] }, "invalid_params");
    expect(unknown.data).toEqual({ items: [{ id: 0, name: "Block" }, { id: 1, name: "Pillar" }, { id: 2, name: "Ramp" }] });
    await rejected(session, "add_gridmap", { path: "Level", cells: [{ position: [0, 0, 0], item: 7 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: "Level", cells: [{ position: [0, 0], item: 0 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: "Level", cells: [{ position: [0, 0, 0], item: 0, orientation: 24 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: "Level", cells: [{ position: [0, 0, 0], item: 0, orientation: [0, 45, 0] }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: "Level", fill: [{ from: [0, 0, 0], to: [200, 0, 200], item: 0 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: "Level", fill: [{ from: [0, 0, 0], item: 0 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { name: "Empty", cells: [{ position: [0, 0, 0], item: 0 }] }, "invalid_params");
    await rejected(session, "add_gridmap", { path: ".", cells: [] }, "invalid_params");
    await rejected(session, "add_gridmap", { mesh_library: vis("metal.tres") }, "invalid_params");
    await rejected(session, "get_gridmap_info", { path: "." }, "invalid_params");
    await rejected(session, "get_gridmap_info", { path: "Level", region: { from: [0, 0, 0] } }, "invalid_params");
    const d = await dump(session);
    expect(node(d, "Level").class).toBe("GridMap");
  });
});
