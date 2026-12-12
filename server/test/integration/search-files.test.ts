import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { addonFiles, addonFileType, sortNames, ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

interface Match {
  path: string;
  type: string;
  score?: number;
}

interface SearchResult {
  matches: Match[];
  total: number;
  truncated: boolean;
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

const search = (params: Record<string, unknown>): Promise<SearchResult> => session.ok<SearchResult>("search_files", params);
const paths = (result: SearchResult): string[] => result.matches.map((m) => m.path);
const all = (matches: Match[]): SearchResult => ({ matches, total: matches.length, truncated: false });

/** Every file search_files can see by default: no hidden, ignored or sidecar files, and not this plugin's own files. */
function visibleFixtureFiles(): string[] {
  const own = [
    "res://data/at_limit.txt", "res://data/big.txt", "res://data/config.json", "res://data/file with spaces.txt",
    "res://data/latin1.txt", "res://data/ümlaut_名前.txt", "res://docs/notes.txt", "res://docs/readme.md",
    "res://fuzzy/hud_kit/readme.txt", "res://fuzzy/map_loader.txt", "res://fuzzy/my_awesome_planet.txt",
    "res://game.gd", "res://icon.svg", "res://main.tscn", "res://project.godot", "res://resources/materials/red.tres",
    "res://scenes/level_one.tscn", "res://scenes/ui/hud.tscn", "res://scripts/enemy_ai.gd", "res://scripts/player.gd",
    "res://settings.gd", "res://shaders/water.gdshader",
  ];
  return sortNames(own);
}

describe("search_files, substring (default)", () => {
  it("matches the path relative to res://, case-insensitively", async () => {
    const expected = all([{ path: "res://scripts/player.gd", type: "GDScript" }]);
    expect(await search({ query: "player" })).toEqual(expected);
    expect(await search({ query: "PLAYER" })).toEqual(expected);
    expect(await search({ query: "scripts/play" })).toEqual(expected);
    expect(await search({ query: "player", match: "substring" })).toEqual(expected);
  });

  it("matches folder parts of the path, and path limits where to look", async () => {
    expect(await search({ query: "ui/", path: "res://scenes" })).toEqual(all([{ path: "res://scenes/ui/hud.tscn", type: "PackedScene" }]));
    expect(await search({ query: "readme" })).toEqual(
      all([
        { path: "res://docs/readme.md", type: "TextFile" },
        { path: "res://fuzzy/hud_kit/readme.txt", type: "TextFile" },
      ]),
    );
    expect(await search({ query: "readme", path: "fuzzy" })).toEqual(all([{ path: "res://fuzzy/hud_kit/readme.txt", type: "TextFile" }]));
  });

  it("returns every visible file for a query every path contains, sorted by path", async () => {
    const result = await search({ query: ".", limit: 1000 });
    const expected = visibleFixtureFiles();
    expect(paths(result)).toEqual(expected);
    expect(result.total).toBe(expected.length);
    expect(result.truncated).toBe(false);
  });

  it("finds names with spaces and non-ASCII characters", async () => {
    expect(await search({ query: "名前" })).toEqual(all([{ path: "res://data/ümlaut_名前.txt", type: "TextFile" }]));
    expect(await search({ query: "ÜMLAUT" })).toEqual(all([{ path: "res://data/ümlaut_名前.txt", type: "TextFile" }]));
    expect(await search({ query: "with spaces" })).toEqual(all([{ path: "res://data/file with spaces.txt", type: "TextFile" }]));
  });
});

describe("search_files, glob", () => {
  it("a pattern without / is matched against the file name at any depth", async () => {
    const scenes = all([
      { path: "res://main.tscn", type: "PackedScene" },
      { path: "res://scenes/level_one.tscn", type: "PackedScene" },
      { path: "res://scenes/ui/hud.tscn", type: "PackedScene" },
    ]);
    expect(await search({ query: "*.tscn", match: "glob" })).toEqual(scenes);
    expect(await search({ query: "*.TSCN", match: "glob" })).toEqual(scenes);
    expect(await search({ query: "hud.tscn", match: "glob" })).toEqual(all([{ path: "res://scenes/ui/hud.tscn", type: "PackedScene" }]));
    expect(await search({ query: "readme.*", match: "glob" })).toEqual(
      all([
        { path: "res://docs/readme.md", type: "TextFile" },
        { path: "res://fuzzy/hud_kit/readme.txt", type: "TextFile" },
      ]),
    );
    expect(await search({ query: "*.tscn", match: "glob", path: "res://scenes" })).toEqual(all(scenes.matches.slice(1)));
    // The name only: folder names do not match a pattern without /.
    expect(await search({ query: "scenes", match: "glob" })).toEqual(all([]));
    expect(await search({ query: "hud*", match: "glob" })).toEqual(all([{ path: "res://scenes/ui/hud.tscn", type: "PackedScene" }]));
  });

  it("with a /, * stays inside one folder of the relative path", async () => {
    expect(await search({ query: "scenes/*.tscn", match: "glob" })).toEqual(all([{ path: "res://scenes/level_one.tscn", type: "PackedScene" }]));
    expect(await search({ query: "scenes/*/*.tscn", match: "glob" })).toEqual(all([{ path: "res://scenes/ui/hud.tscn", type: "PackedScene" }]));
  });

  it("** crosses folders, and **/ also matches the top level", async () => {
    const scenes = all([
      { path: "res://main.tscn", type: "PackedScene" },
      { path: "res://scenes/level_one.tscn", type: "PackedScene" },
      { path: "res://scenes/ui/hud.tscn", type: "PackedScene" },
    ]);
    expect(await search({ query: "**/*.tscn", match: "glob" })).toEqual(scenes);
    expect(await search({ query: "**/*.TSCN", match: "glob" })).toEqual(scenes);
    expect(await search({ query: "scenes/**", match: "glob" })).toEqual(all(scenes.matches.slice(1)));
  });

  it("? matches exactly one character and [] a character class", async () => {
    expect(await search({ query: "scripts/??????.gd", match: "glob" })).toEqual(all([{ path: "res://scripts/player.gd", type: "GDScript" }]));
    expect(await search({ query: "scripts/?????.gd", match: "glob" })).toEqual(all([]));
    expect(await search({ query: "scripts/[ep]*.gd", match: "glob" })).toEqual(
      all([
        { path: "res://scripts/enemy_ai.gd", type: "GDScript" },
        { path: "res://scripts/player.gd", type: "GDScript" },
      ]),
    );
    expect(await search({ query: "scripts/[!e]*.gd", match: "glob" })).toEqual(all([{ path: "res://scripts/player.gd", type: "GDScript" }]));
    expect(await search({ query: "data/file with spaces.txt", match: "glob" })).toEqual(all([{ path: "res://data/file with spaces.txt", type: "TextFile" }]));
  });
});

describe("search_files, fuzzy", () => {
  it("favours consecutive characters at word starts over scattered word starts", async () => {
    const result = await search({ query: "map", match: "fuzzy" });
    const p = paths(result);
    expect(p[0]).toBe("res://fuzzy/map_loader.txt");
    expect(p[1]).toBe("res://fuzzy/my_awesome_planet.txt");
    expect(result.matches[0]?.score).toBeGreaterThan(result.matches[1]?.score as number);
  });

  it("favours matches in the file name over matches in folder names", async () => {
    const result = await search({ query: "hud", match: "fuzzy" });
    expect(paths(result)).toEqual(["res://scenes/ui/hud.tscn", "res://fuzzy/hud_kit/readme.txt"]);
    expect(result.matches[0]?.score).toBeGreaterThan(result.matches[1]?.score as number);
  });

  it("favours a consecutive run after a word start over scattered characters", async () => {
    const result = await search({ query: "cfg", match: "fuzzy", path: "res://addons/godot_mcp_max" });
    const p = paths(result);
    expect(p[0]).toBe("res://addons/godot_mcp_max/plugin.cfg");
    expect(p).toContain("res://addons/godot_mcp_max/core/fuzzy.gd");
    expect(p.indexOf("res://addons/godot_mcp_max/core/fuzzy.gd")).toBeGreaterThan(0);
  });

  it("sorts by score, then by path, and every score is a positive integer", async () => {
    const result = await search({ query: "gd", match: "fuzzy", limit: 1000 });
    expect(result.matches.length).toBeGreaterThan(5);
    for (let i = 1; i < result.matches.length; i++) {
      const a = result.matches[i - 1] as Match;
      const b = result.matches[i] as Match;
      expect(Number.isInteger(a.score) && (a.score as number) > 0).toBe(true);
      const ordered = (a.score as number) > (b.score as number) || (a.score === b.score && sortNames([a.path, b.path])[0] === a.path);
      expect(ordered, `${a.path} (${a.score}) before ${b.path} (${b.score})`).toBe(true);
    }
  });

  it("requires the characters in order", async () => {
    expect(await search({ query: "dhu", match: "fuzzy", path: "res://scenes" })).toEqual(all([]));
    expect(await search({ query: "zzqx", match: "fuzzy" })).toEqual(all([]));
    const ordered = await search({ query: "lvlone", match: "fuzzy" });
    expect(paths(ordered)).toEqual(["res://scenes/level_one.tscn"]);
  });
});

describe("search_files filters", () => {
  it("types match the type or a parent class", async () => {
    expect(await search({ query: "icon", types: ["Texture2D"] })).toEqual(all([{ path: "res://icon.svg", type: "CompressedTexture2D" }]));
    expect(await search({ query: ".", types: ["Material"] })).toEqual(all([{ path: "res://resources/materials/red.tres", type: "StandardMaterial3D" }]));
    expect(await search({ query: ".", types: ["PackedScene"] })).toEqual(
      all([
        { path: "res://main.tscn", type: "PackedScene" },
        { path: "res://scenes/level_one.tscn", type: "PackedScene" },
        { path: "res://scenes/ui/hud.tscn", type: "PackedScene" },
      ]),
    );
    expect(await search({ query: ".", types: ["Script"], path: "res://scripts" })).toEqual(
      all([
        { path: "res://scripts/enemy_ai.gd", type: "GDScript" },
        { path: "res://scripts/player.gd", type: "GDScript" },
      ]),
    );
    expect(await search({ query: ".", types: ["Shader", "JSON"] })).toEqual(
      all([
        { path: "res://data/config.json", type: "JSON" },
        { path: "res://shaders/water.gdshader", type: "Shader" },
      ]),
    );
    expect(await search({ query: ".", types: ["NoSuchType"] })).toEqual(all([]));
  });

  it("extensions are compared without the dot and case-insensitively", async () => {
    const scripts = all([
      { path: "res://scripts/enemy_ai.gd", type: "GDScript" },
      { path: "res://scripts/player.gd", type: "GDScript" },
    ]);
    expect(await search({ query: "scripts/", extensions: ["gd"] })).toEqual(scripts);
    expect(await search({ query: "scripts/", extensions: [".GD"] })).toEqual(scripts);
    expect(await search({ query: "scripts/", extensions: ["uid"] })).toEqual(
      all([
        { path: "res://scripts/enemy_ai.gd.uid", type: "" },
        { path: "res://scripts/player.gd.uid", type: "" },
      ]),
    );
    expect(await search({ query: "icon", extensions: ["import"] })).toEqual(all([{ path: "res://icon.svg.import", type: "" }]));
    expect((await session.fail("search_files", { query: "x", extensions: ["a/b"] })).code).toBe("invalid_params");
  });

  it("limit cuts the sorted list and reports the total", async () => {
    const query = { query: "**/*.tscn", match: "glob" };
    const one = await search({ ...query, limit: 1 });
    expect(one).toEqual({ matches: [{ path: "res://main.tscn", type: "PackedScene" }], total: 3, truncated: true });
    expect((await search({ ...query, limit: 2 })).truncated).toBe(true);
    expect((await search({ ...query, limit: 3 })).truncated).toBe(false);
    expect((await search({ ...query, limit: 1000 })).truncated).toBe(false);
    const files = visibleFixtureFiles();
    const capped = await search({ query: ".", limit: 10 });
    expect(capped).toEqual({ matches: files.slice(0, 10).map((p) => ({ path: p, type: typeOf(p) })), total: files.length, truncated: true });
    for (const limit of [0, 1001, 1.5, "10"]) {
      expect((await session.fail("search_files", { ...query, limit })).code, String(limit)).toBe("invalid_params");
    }
  });

  it("include_hidden reaches dot folders; .gdignore folders stay out", async () => {
    expect(await search({ query: "secret" })).toEqual(all([]));
    expect(await search({ query: "secret", include_hidden: true })).toEqual(all([{ path: "res://.hidden_stuff/secret.txt", type: "" }]));
    expect(await search({ query: "draft", include_hidden: true })).toEqual(all([{ path: "res://docs/.draft.txt", type: "" }]));
    expect(await search({ query: "raw.txt", include_hidden: true })).toEqual(all([]));
    expect(await search({ query: "deep", include_hidden: true })).toEqual(all([]));
    expect(await search({ query: "raw", path: "res://ignored_assets" })).toEqual(all([]));
    // Godot keeps a .gdignore in .godot, so its contents stay out as well.
    expect(fs.existsSync(path.join(session.projectDir, ".godot", ".gdignore"))).toBe(true);
    expect(await search({ query: ".godot/", include_hidden: true })).toEqual(all([]));
  });
});

describe("search_files and this plugin's folder", () => {
  it("skips addons/godot_mcp_max/ unless path points inside it", async () => {
    expect(await search({ query: "godot_mcp_max" })).toEqual(all([]));
    expect(await search({ query: "plugin.cfg", match: "glob" })).toEqual(all([]));
    expect(await search({ query: "cfg", match: "fuzzy" })).toEqual(all([{ path: "res://data/config.json", type: "JSON", score: expect.any(Number) as number }]));
    expect(await search({ query: ".", path: "res://addons" })).toEqual(all([]));
    // "*" as a glob matches every file name, LICENSE (no extension) too.
    const inside = await search({ query: "*", match: "glob", path: "res://addons/godot_mcp_max", limit: 1000 });
    expect(paths(inside)).toEqual(sortNames(addonFiles()));
    expect(inside.matches.every((m) => m.type === addonFileType(m.path))).toBe(true);
    const core = await search({ query: "*.gd", match: "glob", path: "addons/godot_mcp_max/core" });
    expect(paths(core)).toEqual(sortNames(addonFiles().filter((f) => f.startsWith("res://addons/godot_mcp_max/core/"))));
    expect(paths(core)).toContain("res://addons/godot_mcp_max/core/value_parser.gd");
  });
});

describe("search_files errors", () => {
  it("query is required and non-empty; match must be known", async () => {
    for (const params of [{}, { query: "" }, { query: 3 }, { query: "a", match: "regex" }, { query: "a", types: "Texture2D" }, { query: "a", include_hidden: "no" }]) {
      expect((await session.fail("search_files", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });

  it("refuses paths outside res://, and reports a missing folder with suggestions", async () => {
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("search_files", { query: "a", path: p })).code, p).toBe("invalid_params");
    }
    const missing = await session.fail("search_files", { query: "a", path: "res://scritps" });
    expect(missing.code).toBe("not_found");
    expect((missing.data?.suggestions as string[])[0]).toBe("res://scripts");
    expect(fs.existsSync(path.join(session.projectDir, "scripts"))).toBe(true);
  });
});

function typeOf(p: string): string {
  if (p.startsWith("res://addons/")) return addonFileType(p);
  const known: Record<string, string> = {
    "res://data/config.json": "JSON",
    "res://game.gd": "GDScript",
    "res://icon.svg": "CompressedTexture2D",
    "res://main.tscn": "PackedScene",
    "res://project.godot": "",
  };
  return known[p] ?? "TextFile";
}
