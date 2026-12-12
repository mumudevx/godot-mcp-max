import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

interface Match {
  path: string;
  line: number;
  column: number;
  text: string;
  text_truncated?: boolean;
  before?: string[];
  after?: string[];
}

interface GrepResult {
  matches: Match[];
  files_searched: number;
  files_matched: number;
  skipped: number;
  truncated: boolean;
}

/** Files only this test needs, in their own folder so other counts stay put. */
function writeEdgeCases(dir: string): void {
  const gen = path.join(dir, "generated");
  fs.mkdirSync(gen);
  fs.writeFileSync(path.join(gen, "long_line.txt"), `${"x".repeat(450)}needle_long${"y".repeat(100)}\nshort needle_long\n`);
  fs.writeFileSync(path.join(gen, "crlf.txt"), "first\r\nneedle_crlf here\r\nlast\r\n");
  fs.writeFileSync(path.join(gen, "bom.txt"), Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from("needle_bom at start\n")]));
  fs.writeFileSync(path.join(gen, "unicode.txt"), "名前 needle_uni\n");
  fs.writeFileSync(path.join(gen, "nul.txt"), Buffer.from("needle_nul\u0000binary\n", "utf8"));
  fs.writeFileSync(path.join(gen, "no_newline.txt"), "needle_end");
}

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start(writeEdgeCases);
});

afterAll(async () => {
  // The invalid regular expression case makes the engine log its reason.
  await session?.stop([/missing closing parenthesis/, /unmatched closing parenthesis/]);
});

const grep = (params: Record<string, unknown>): Promise<GrepResult> => session.ok<GrepResult>("search_in_files", params);

const notesLine2 = "The health of the player is tracked in scripts/player.gd.";
const notesLine3 = "healthy, unhealthy and health are different words.";

describe("search_in_files, plain text", () => {
  it("finds every line with the text, case-insensitive by default, with 1-based line and column", async () => {
    expect(await grep({ query: "health", path: "res://docs" })).toEqual({
      matches: [
        { path: "res://docs/notes.txt", line: 2, column: 5, text: notesLine2 },
        { path: "res://docs/notes.txt", line: 3, column: 1, text: notesLine3 },
      ],
      files_searched: 2,
      files_matched: 1,
      skipped: 0,
      truncated: false,
    });
  });

  it("case_sensitive", async () => {
    const insensitive = await grep({ query: "max_health", path: "res://scripts" });
    expect(insensitive.matches).toEqual([
      { path: "res://scripts/player.gd", line: 4, column: 7, text: "const MAX_HEALTH: int = 100" },
      { path: "res://scripts/player.gd", line: 6, column: 19, text: "var health: int = MAX_HEALTH" },
    ]);
    expect((await grep({ query: "max_health", path: "res://scripts", case_sensitive: true })).matches).toEqual([]);
    expect((await grep({ query: "MAX_HEALTH", path: "res://scripts", case_sensitive: true })).matches).toHaveLength(2);
  });

  it("whole_word skips the text inside longer words", async () => {
    expect((await grep({ query: "health", path: "res://docs", whole_word: true })).matches).toEqual([
      { path: "res://docs/notes.txt", line: 2, column: 5, text: notesLine2 },
      { path: "res://docs/notes.txt", line: 3, column: 24, text: notesLine3 },
    ]);
    expect((await grep({ query: "HEALTHY", path: "res://docs", whole_word: true, case_sensitive: true })).matches).toEqual([]);
    // Regex characters in the query are literal.
    expect((await grep({ query: "health.", path: "res://docs", whole_word: true })).matches).toEqual([]);
    expect((await grep({ query: "player.gd", path: "res://docs", whole_word: true })).matches).toEqual([
      { path: "res://docs/notes.txt", line: 2, column: 48, text: notesLine2 },
    ]);
  });

  it("several matches on one line give one result at the first column", async () => {
    expect((await grep({ query: "player", path: "res://scripts" })).matches).toEqual([
      { path: "res://scripts/enemy_ai.gd", line: 2, column: 30, text: "## Enemy brain. Mentions the player twice: player, PLAYER." },
      { path: "res://scripts/player.gd", line: 2, column: 4, text: "## Player script used by the fixture's search tests." },
    ]);
  });

  it("columns count characters, not bytes; CRLF, a BOM and a missing final newline are handled", async () => {
    const gen = "res://generated";
    expect((await grep({ query: "needle_uni", path: gen })).matches).toEqual([{ path: `${gen}/unicode.txt`, line: 1, column: 4, text: "名前 needle_uni" }]);
    expect((await grep({ query: "needle_crlf", path: gen, context_lines: 1 })).matches).toEqual([
      { path: `${gen}/crlf.txt`, line: 2, column: 1, text: "needle_crlf here", before: ["first"], after: ["last"] },
    ]);
    expect((await grep({ query: "needle_bom", path: gen })).matches).toEqual([{ path: `${gen}/bom.txt`, line: 1, column: 1, text: "needle_bom at start" }]);
    expect((await grep({ query: "needle_end", path: gen })).matches).toEqual([{ path: `${gen}/no_newline.txt`, line: 1, column: 1, text: "needle_end" }]);
  });

  it("cuts long lines to 400 characters and flags them", async () => {
    const result = await grep({ query: "needle_long", path: "res://generated" });
    expect(result.matches).toEqual([
      { path: "res://generated/long_line.txt", line: 1, column: 451, text: "x".repeat(400), text_truncated: true },
      { path: "res://generated/long_line.txt", line: 2, column: 7, text: "short needle_long" },
    ]);
  });
});

describe("search_in_files, regular expressions", () => {
  it("regex uses PCRE2 syntax, case-insensitive unless case_sensitive", async () => {
    expect((await grep({ query: "^func\\s+(\\w+)\\(", regex: true, path: "res://scripts" })).matches).toEqual([
      { path: "res://scripts/player.gd", line: 9, column: 1, text: "func take_damage(amount: int) -> void:" },
    ]);
    expect((await grep({ query: "^FUNC", regex: true, path: "res://scripts" })).matches).toHaveLength(1);
    expect((await grep({ query: "^FUNC", regex: true, case_sensitive: true, path: "res://scripts" })).matches).toEqual([]);
    expect((await grep({ query: "h[e]alth\\b", regex: true, whole_word: true, path: "res://docs" })).matches.map((m) => m.column)).toEqual([5, 24]);
  });

  it("an invalid pattern is invalid_params with the engine's reason, offset relative to the pattern", async () => {
    const error = await session.fail("search_in_files", { query: "a(b", regex: true });
    expect(error.code).toBe("invalid_params");
    expect(error.message).toContain("missing closing parenthesis at offset 3");
    expect(error.data).toEqual({ reason: "missing closing parenthesis at offset 3" });
    expect(error.hint).toContain("PCRE2");
    const wrapped = await session.fail("search_in_files", { query: "a(b", regex: true, whole_word: true, case_sensitive: true });
    expect(wrapped.data).toEqual({ reason: "missing closing parenthesis at offset 3" });
    // The pattern is checked on its own, so the whole_word wrapper cannot
    // turn an invalid pattern into a valid one.
    const unbalanced = await session.fail("search_in_files", { query: "a)(?:b", regex: true, whole_word: true });
    // The engine's PCRE2 reports the offset after the parenthesis; the one in
    // Godot 4.5 reports the parenthesis itself.
    expect(unbalanced.data).toEqual({ reason: expect.stringMatching(/^unmatched closing parenthesis at offset [12]$/) });
    // Without regex the same text is literal and valid.
    expect((await grep({ query: "a(b", path: "res://docs" })).matches).toEqual([]);
  });
});

describe("search_in_files, context, limits and skipped files", () => {
  it("context_lines from 0 to 5, clipped at the start and end of the file", async () => {
    const zero = await grep({ query: "take_damage", path: "res://scripts", context_lines: 0 });
    expect(zero.matches[0]).toEqual({ path: "res://scripts/player.gd", line: 9, column: 6, text: "func take_damage(amount: int) -> void:" });
    const two = await grep({ query: "take_damage", path: "res://scripts", context_lines: 2 });
    expect(two.matches[0]).toEqual({
      path: "res://scripts/player.gd",
      line: 9,
      column: 6,
      text: "func take_damage(amount: int) -> void:",
      before: ["", ""],
      after: ["\thealth -= amount", "\tif health <= 0:"],
    });
    const five = await grep({ query: "extends Node2D", path: "res://scripts", context_lines: 5 });
    expect(five.matches[0]).toEqual({
      path: "res://scripts/player.gd",
      line: 1,
      column: 1,
      text: "extends Node2D",
      before: [],
      after: ["## Player script used by the fixture's search tests.", "", "const MAX_HEALTH: int = 100", "", "var health: int = MAX_HEALTH"],
    });
    const end = await grep({ query: "queue_free", path: "res://scripts", context_lines: 5 });
    expect(end.matches[0]?.after).toEqual([]);
    expect(end.matches[0]?.before).toEqual(["", "", "func take_damage(amount: int) -> void:", "\thealth -= amount", "\tif health <= 0:"]);
    for (const context_lines of [-1, 6, 1.5, "2"]) {
      expect((await session.fail("search_in_files", { query: "a", context_lines })).code, String(context_lines)).toBe("invalid_params");
    }
  });

  it("limit stops at that many matches and reports truncated", async () => {
    const everything = await grep({ query: "health", limit: 2000 });
    expect(everything.truncated).toBe(false);
    const n = everything.matches.length;
    expect(n).toBeGreaterThan(5);
    const atLimit = await grep({ query: "health", limit: n });
    expect(atLimit).toEqual(everything);
    const below = await grep({ query: "health", limit: n - 1 });
    expect(below.truncated).toBe(true);
    expect(below.matches).toEqual(everything.matches.slice(0, n - 1));
    const one = await grep({ query: "health", limit: 1 });
    expect(one.matches).toEqual(everything.matches.slice(0, 1));
    expect(one.truncated).toBe(true);
    for (const limit of [0, 2001, "5"]) {
      expect((await session.fail("search_in_files", { query: "a", limit })).code, String(limit)).toBe("invalid_params");
    }
  });

  it("searches a file of exactly 2 MB, skips one byte more and files that are not valid UTF-8", async () => {
    const result = await grep({ query: "needle_at_limit", path: "res://data" });
    expect(result).toEqual({
      matches: [{ path: "res://data/at_limit.txt", line: 1, column: 1, text: "needle_at_limit" }],
      // at_limit.txt, config.json, "file with spaces.txt" and "ümlaut_名前.txt"; big.txt and latin1.txt are skipped.
      files_searched: 4,
      files_matched: 1,
      skipped: 2,
      truncated: false,
    });
    expect((await grep({ query: "latin-1", path: "res://data" })).matches).toEqual([]);
    const nul = await grep({ query: "needle_nul", path: "res://generated" });
    expect(nul.matches).toEqual([]);
    expect(nul.skipped).toBe(1);
  });

  it("extensions limit the files; the default leaves out other types; an empty list searches all", async () => {
    expect((await grep({ query: "xmlns" })).matches).toEqual([]);
    const svg = await grep({ query: "xmlns", extensions: ["svg"] });
    expect(svg).toEqual({
      matches: [{ path: "res://icon.svg", line: 1, column: 6, text: '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#478cbf"/></svg>' }],
      files_searched: 1,
      files_matched: 1,
      skipped: 0,
      truncated: false,
    });
    expect((await grep({ query: "xmlns", extensions: [".SVG"] })).matches).toHaveLength(1);
    expect((await grep({ query: "xmlns", extensions: [] })).matches.map((m) => m.path)).toEqual(["res://icon.svg"]);
    expect((await grep({ query: "uid://b3mcpmaxplyr", extensions: ["uid"] })).matches).toEqual([
      { path: "res://scripts/player.gd.uid", line: 1, column: 1, text: "uid://b3mcpmaxplyr" },
    ]);
    expect((await grep({ query: "difficulty", extensions: ["gd"] })).matches).toEqual([]);
    expect((await grep({ query: "difficulty", extensions: ["json"] })).matches).toHaveLength(1);
  });

  it("include_hidden reaches dot files and folders; .gdignore folders stay out", async () => {
    expect((await grep({ query: "mentioned here" })).matches).toEqual([]);
    expect((await grep({ query: "mentioned here", include_hidden: true })).matches).toEqual([
      { path: "res://.hidden_stuff/secret.txt", line: 1, column: 34, text: "This folder is hidden; health is mentioned here." },
    ]);
    expect((await grep({ query: "hidden draft", include_hidden: true })).matches).toEqual([
      { path: "res://docs/.draft.txt", line: 1, column: 1, text: "Hidden draft; health." },
    ]);
    expect((await grep({ query: "Ignored raw data", include_hidden: true })).matches).toEqual([]);
    expect((await grep({ query: "Ignored raw data", path: "res://ignored_assets", include_hidden: true })).matches).toEqual([]);
  });
});

describe("search_in_files and this plugin's folder", () => {
  it("skips addons/godot_mcp_max/ unless path points inside it", async () => {
    expect(await grep({ query: "LOG_PREFIX" })).toEqual({ matches: [], files_searched: expect.any(Number) as number, files_matched: 0, skipped: 3, truncated: false });
    expect((await grep({ query: "LOG_PREFIX", path: "res://addons" })).files_searched).toBe(0);
    const inside = await grep({ query: "const LOG_PREFIX", path: "res://addons/godot_mcp_max" });
    expect(inside.matches).toEqual([
      { path: "res://addons/godot_mcp_max/plugin.gd", line: expect.any(Number) as number, column: 1, text: 'const LOG_PREFIX: String = "[godot-mcp-max]"' },
    ]);
    const core = await grep({ query: "check_writable", path: "res://addons/godot_mcp_max/core" });
    expect(core.matches.map((m) => m.path)).toContain("res://addons/godot_mcp_max/core/paths.gd");
    // project.godot names the plugin and is still searched.
    expect((await grep({ query: "godot_mcp_max/plugin.cfg" })).matches.map((m) => m.path)).toEqual(["res://project.godot"]);
  });
});

describe("search_in_files errors", () => {
  it("validates every parameter", async () => {
    const bad = [
      {},
      { query: "" },
      { query: 1 },
      { query: "a", regex: "yes" },
      { query: "a", case_sensitive: 0 },
      { query: "a", whole_word: "no" },
      { query: "a", extensions: "gd" },
      { query: "a", extensions: [""] },
      { query: "a", include_hidden: 1 },
    ];
    for (const params of bad) {
      expect((await session.fail("search_in_files", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });

  it("refuses paths outside res:// and reports missing folders", async () => {
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("search_in_files", { query: "a", path: p })).code, p).toBe("invalid_params");
    }
    const missing = await session.fail("search_in_files", { query: "a", path: "res://doc" });
    expect(missing.code).toBe("not_found");
    expect((missing.data?.suggestions as string[])[0]).toBe("res://docs");
    expect((await session.fail("search_in_files", { query: "a", path: "res://docs/notes.txt" })).code).toBe("invalid_params");
  });
});
