import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { addonFileType, addonListing, ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

interface FileEntry {
  name: string;
  type: string;
}

interface Folder {
  name: string;
  path: string;
  dirs?: Folder[];
  dirs_omitted?: number;
  files: FileEntry[];
  file_count: number;
  ignored?: boolean;
}

interface TreeResult {
  root: Folder;
  total_entries: number;
  returned_entries: number;
  truncated: boolean;
}

const file = (name: string, type: string): FileEntry => ({ name, type });
const text = (name: string): FileEntry => file(name, "TextFile");

function folder(p: string, files: FileEntry[], dirs: Folder[] | number = []): Folder {
  const out: Folder = { name: p === "res://" ? "res://" : path.posix.basename(p), path: p, files, file_count: files.length };
  if (typeof dirs === "number") out.dirs_omitted = dirs;
  else out.dirs = dirs;
  return out;
}

function ignored(p: string): Folder {
  return { ...folder(p, []), ignored: true };
}

/** The addon folder as the plugin lists it with the start folder at the given depth. */
function addonFolder(p: string, rel: string, depth: number, maxDepth: number): Folder {
  const listing = addonListing(rel);
  const files = listing.files.map((n) => file(n, addonFileType(n)));
  if (depth >= maxDepth) return folder(p, files, listing.dirs.length > 0 ? listing.dirs.length : []);
  return folder(
    p,
    files,
    listing.dirs.map((d) => addonFolder(`${p}/${d}`, rel ? `${rel}/${d}` : d, depth + 1, maxDepth)),
  );
}

/** Number of entries below the start folder, the way the plugin counts total_entries. */
function countEntries(f: Folder): number {
  return f.files.length + (f.dirs ?? []).reduce((sum, d) => sum + 1 + countEntries(d), 0);
}

const dataFiles = [
  text("at_limit.txt"),
  text("big.txt"),
  file("config.json", "JSON"),
  text("file with spaces.txt"),
  text("latin1.txt"),
  text("ümlaut_名前.txt"),
];

/** The fixture at the default depth of 3. */
function expectedRoot(): Folder {
  return folder(
    "res://",
    [file("game.gd", "GDScript"), file("icon.svg", "CompressedTexture2D"), file("main.tscn", "PackedScene"), file("project.godot", ""), file("settings.gd", "GDScript")],
    [
      folder("res://addons", [], [addonFolder("res://addons/godot_mcp_max", "", 3, 3)]),
      folder("res://data", dataFiles),
      folder("res://docs", [text("notes.txt"), text("readme.md")]),
      folder("res://fuzzy", [text("map_loader.txt"), text("my_awesome_planet.txt")], [folder("res://fuzzy/hud_kit", [text("readme.txt")])]),
      ignored("res://ignored_assets"),
      folder("res://resources", [], [folder("res://resources/materials", [file("red.tres", "StandardMaterial3D")])]),
      folder("res://scenes", [file("level_one.tscn", "PackedScene")], [folder("res://scenes/ui", [file("hud.tscn", "PackedScene")])]),
      folder("res://scripts", [file("enemy_ai.gd", "GDScript"), file("player.gd", "GDScript")]),
      folder("res://shaders", [file("water.gdshader", "Shader")]),
    ],
  );
}

function complete(root: Folder): TreeResult {
  const total = countEntries(root);
  return { root, total_entries: total, returned_entries: total, truncated: false };
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

const tree = (params: Record<string, unknown> = {}): Promise<TreeResult> => session.ok<TreeResult>("get_filesystem_tree", params);

describe("get_filesystem_tree", () => {
  it("lists the fixture exactly with the defaults (depth 3, hidden and sidecar files left out, .gdignore folder flagged)", async () => {
    expect(await tree()).toEqual(complete(expectedRoot()));
  });

  it("max_depth 1 (lower bound) lists the start folder's files and counts its subfolders", async () => {
    const root = folder("res://", expectedRoot().files, 9);
    expect(await tree({ max_depth: 1 })).toEqual({ root, total_entries: 5, returned_entries: 5, truncated: false });
  });

  it("max_depth 2 replaces dirs by dirs_omitted only where subfolders exist", async () => {
    const result = await tree({ max_depth: 2, path: "res://scenes" });
    expect(result).toEqual(complete(folder("res://scenes", [file("level_one.tscn", "PackedScene")], [folder("res://scenes/ui", [file("hud.tscn", "PackedScene")])])));
    const shallow = await tree({ max_depth: 1, path: "res://scenes" });
    expect(shallow.root).toEqual(folder("res://scenes", [file("level_one.tscn", "PackedScene")], 1));
    const leaf = await tree({ max_depth: 1, path: "res://scripts" });
    expect(leaf.root.dirs).toEqual([]);
    expect(leaf.root.dirs_omitted).toBeUndefined();
  });

  it("max_depth 20 (upper bound) lists the whole addon", async () => {
    const root = addonFolder("res://addons/godot_mcp_max", "", 1, 20);
    expect(await tree({ path: "res://addons/godot_mcp_max", max_depth: 20 })).toEqual(complete(root));
  });

  it("rejects max_depth outside 1 to 20 and non-integers", async () => {
    for (const max_depth of [0, 21, -1, 2.5, "3", true]) {
      const error = await session.fail("get_filesystem_tree", { max_depth });
      expect(error.code, String(max_depth)).toBe("invalid_params");
      expect(error.message).toContain("max_depth");
    }
  });

  it("accepts relative and unnormalised paths", async () => {
    const expected = complete(folder("res://scenes/ui", [file("hud.tscn", "PackedScene")]));
    expect(await tree({ path: "scenes/ui" })).toEqual(expected);
    expect(await tree({ path: "res://scenes/./ui/" })).toEqual(expected);
    expect(await tree({ path: "res://scenes//ui" })).toEqual(expected);
    expect(await tree({ path: "scenes/../scenes/ui" })).toEqual(expected);
    expect(await tree({ path: "" })).toEqual(complete(expectedRoot()));
  });

  it("include keeps only matching file names (case-insensitive), folders stay", async () => {
    const result = await tree({ path: "res://scenes", include: ["*.TSCN"] });
    expect(result).toEqual(complete(folder("res://scenes", [file("level_one.tscn", "PackedScene")], [folder("res://scenes/ui", [file("hud.tscn", "PackedScene")])])));
    const gd = await tree({ max_depth: 1, include: ["*.gd", "icon.*"] });
    expect(gd.root).toEqual(folder("res://", [file("game.gd", "GDScript"), file("icon.svg", "CompressedTexture2D"), file("settings.gd", "GDScript")], 9));
    const none = await tree({ path: "res://data", include: ["*.png"] });
    expect(none.root).toEqual(folder("res://data", []));
  });

  it("exclude drops matching file names, and wins over include", async () => {
    const result = await tree({ path: "res://data", exclude: ["*.txt"] });
    expect(result.root).toEqual(folder("res://data", [file("config.json", "JSON")]));
    const both = await tree({ path: "res://data", include: ["*.txt", "*.json"], exclude: ["big.*", "at_?imit.txt"] });
    expect(both.root).toEqual(folder("res://data", [file("config.json", "JSON"), text("file with spaces.txt"), text("latin1.txt"), text("ümlaut_名前.txt")]));
  });

  it("lists names with spaces and non-ASCII characters", async () => {
    const result = await tree({ path: "res://data" });
    expect(result).toEqual(complete(folder("res://data", dataFiles)));
  });

  it("include_hidden shows dot entries, including .godot", async () => {
    const root = await tree({ max_depth: 1, include_hidden: true });
    expect(root.root.dirs_omitted).toBe(11);
    const docs = await tree({ path: "res://docs", include_hidden: true });
    expect(docs.root).toEqual(folder("res://docs", [text(".draft.txt"), text("notes.txt"), text("readme.md")].map((f) => (f.name === ".draft.txt" ? file(f.name, "") : f))));
    const hidden = await tree({ include_hidden: true, max_depth: 2 });
    const names = (hidden.root.dirs ?? []).map((d) => d.name);
    expect(names.slice(0, 3)).toEqual([".godot", ".hidden_stuff", "addons"]);
    // Godot keeps a .gdignore in .godot.
    expect((hidden.root.dirs ?? [])[0]).toEqual(ignored("res://.godot"));
    const secret = (hidden.root.dirs ?? []).find((d) => d.name === ".hidden_stuff");
    expect(secret).toEqual(folder("res://.hidden_stuff", [file("secret.txt", "")]));
  });

  it("an explicitly requested hidden folder is listed", async () => {
    expect(await tree({ path: "res://.hidden_stuff" })).toEqual(complete(folder("res://.hidden_stuff", [file("secret.txt", "")])));
  });

  it("a folder with .gdignore is flagged and not opened, even when requested directly or with include_hidden", async () => {
    expect(await tree({ path: "res://ignored_assets" })).toEqual(complete(ignored("res://ignored_assets")));
    expect(await tree({ path: "res://ignored_assets", include_hidden: true, max_depth: 5 })).toEqual(complete(ignored("res://ignored_assets")));
    expect(fs.existsSync(path.join(session.projectDir, "ignored_assets", "sub", "deep.txt"))).toBe(true);
  });

  it("include_import_files shows *.import and *.uid files", async () => {
    const scripts = await tree({ path: "res://scripts", include_import_files: true });
    expect(scripts.root).toEqual(
      folder("res://scripts", [file("enemy_ai.gd", "GDScript"), file("enemy_ai.gd.uid", ""), file("player.gd", "GDScript"), file("player.gd.uid", "")]),
    );
    const root = await tree({ max_depth: 1, include_import_files: true });
    expect(root.root.files.map((f) => f.name)).toEqual([
      "game.gd", "game.gd.uid", "icon.svg", "icon.svg.import", "main.tscn", "project.godot", "settings.gd", "settings.gd.uid",
    ]);
  });

  it("max_entries cuts breadth-first and reports truncated with the total", async () => {
    // res://scenes holds 3 entries: the ui folder, level_one.tscn, and ui/hud.tscn.
    const full = complete(folder("res://scenes", [file("level_one.tscn", "PackedScene")], [folder("res://scenes/ui", [file("hud.tscn", "PackedScene")])]));
    expect(await tree({ path: "res://scenes", max_entries: 3 })).toEqual(full);
    expect(await tree({ path: "res://scenes", max_entries: 4 })).toEqual(full);
    const two = await tree({ path: "res://scenes", max_entries: 2 });
    expect(two).toEqual({
      root: folder("res://scenes", [file("level_one.tscn", "PackedScene")], [{ ...folder("res://scenes/ui", []), file_count: 1 }]),
      total_entries: 3,
      returned_entries: 2,
      truncated: true,
    });
    const one = await tree({ path: "res://scenes", max_entries: 1 });
    expect(one).toEqual({
      root: { ...folder("res://scenes", [], [{ ...folder("res://scenes/ui", []), file_count: 1 }]), file_count: 1 },
      total_entries: 3,
      returned_entries: 1,
      truncated: true,
    });
    const big = await tree({ max_entries: 10000 });
    expect(big.truncated).toBe(false);
    for (const max_entries of [0, 10001, "5"]) {
      expect((await session.fail("get_filesystem_tree", { max_entries })).code).toBe("invalid_params");
    }
  });

  it("validates include, exclude and the booleans", async () => {
    for (const params of [{ include: "*.gd" }, { exclude: [1] }, { include_hidden: "yes" }, { include_import_files: 1 }, { path: 5 }]) {
      expect((await session.fail("get_filesystem_tree", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });

  it("refuses paths outside res://", async () => {
    for (const p of TRAVERSAL_PATHS) {
      const error = await session.fail("get_filesystem_tree", { path: p });
      expect(error.code, p).toBe("invalid_params");
      expect(error.hint, p).toBeTruthy();
    }
  });

  it("a missing folder is not_found with close suggestions; a file is invalid_params", async () => {
    const error = await session.fail("get_filesystem_tree", { path: "res://scens" });
    expect(error.code).toBe("not_found");
    expect(error.data?.path).toBe("res://scens");
    const suggestions = error.data?.suggestions as string[];
    expect(suggestions[0]).toBe("res://scenes");
    expect(suggestions.length).toBeLessThanOrEqual(5);
    const nested = await session.fail("get_filesystem_tree", { path: "res://scenes/uii/deeper" });
    expect(nested.code).toBe("not_found");
    expect((nested.data?.suggestions as string[])[0]).toBe("res://scenes/ui");
    const isFile = await session.fail("get_filesystem_tree", { path: "res://main.tscn" });
    expect(isFile.code).toBe("invalid_params");
  });

  it("waits for a running file system scan instead of reporting empty types", async () => {
    const started = await session.ok<{ scanning: boolean }>("internal.rescan");
    expect(started.scanning).toBe(true);
    expect(await tree()).toEqual(complete(expectedRoot()));
  });
});
