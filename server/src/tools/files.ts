import { z } from "zod";
import { defineTool } from "./manifest.js";

const pathParam = z
  .string()
  .default("res://")
  .describe(
    'Folder to start from: a res:// path, or a path relative to res://. Default "res://". ' +
      "user://, absolute paths and paths that leave the project are rejected.",
  );

const includeHidden = z
  .boolean()
  .default(false)
  .describe('Include entries whose name starts with "." (such as .godot). Default false.');

export const getFilesystemTree = defineTool({
  name: "get_filesystem_tree",
  toolset: "core",
  status: "stable",
  title: "Get the project file tree",
  description:
    "Returns the project's folders and files as a nested tree, with the resource type the editor recorded " +
    "for each file (PackedScene, GDScript, CompressedTexture2D, TextFile, ...; \"\" for files the editor does " +
    "not track). Result: {root, total_entries, returned_entries, truncated}. A folder is {name, path, dirs, " +
    "files, file_count, ignored?}; a folder at the depth limit has dirs_omitted (the number of subfolders) " +
    "instead of dirs. Folders come before files, each sorted by name. Folders containing .gdignore are " +
    "listed with ignored: true but not opened. *.import and *.uid files are hidden unless " +
    "include_import_files is true. Use it to learn a project's layout; use search_files to find specific files.",
  input: z.object({
    path: pathParam,
    max_depth: z
      .number()
      .int()
      .min(1)
      .max(20)
      .default(3)
      .describe("Folder levels to list, counting the start folder as 1 (1 to 20). Default 3."),
    include: z
      .array(z.string())
      .max(100)
      .optional()
      .describe('Glob patterns matched against file names, for example ["*.tscn", "*.gd"]. Only matching files are listed.'),
    exclude: z
      .array(z.string())
      .max(100)
      .optional()
      .describe('Glob patterns matched against file names; matching files are left out, for example ["*.png"].'),
    include_hidden: includeHidden,
    include_import_files: z
      .boolean()
      .default(false)
      .describe("Also list the editor's *.import and *.uid files. Default false."),
    max_entries: z
      .number()
      .int()
      .min(1)
      .max(10000)
      .default(2000)
      .describe(
        "Most files and folders to return (1 to 10000). Default 2000. Shallow entries are kept first; " +
          "truncated is true when entries were left out.",
      ),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("get_filesystem_tree", args),
});

export const searchFiles = defineTool({
  name: "search_files",
  toolset: "core",
  status: "stable",
  title: "Search files by path",
  description:
    "Finds project files by path. match: \"substring\" (default; case-insensitive, against the path relative " +
    "to res://), \"glob\" (against the relative path; * stays within one folder, ** crosses folders, ? is one " +
    "character; case-insensitive), or \"fuzzy\" (the query's characters in order; ranked, best first, favouring " +
    "matches in the file name, consecutive characters and starts of words). Filter by resource types (a file " +
    "matches when its type is or inherits one of them, so Texture2D finds imported images) and extensions. " +
    "Result: {matches: [{path, type, score?}], total, truncated}. Files in hidden folders and folders with " +
    ".gdignore are skipped; *.import and *.uid files only appear when extensions names them.",
  input: z.object({
    query: z.string().min(1).describe("Text, glob or fuzzy query to match against paths relative to res://."),
    match: z.enum(["substring", "glob", "fuzzy"]).default("substring").describe("How to match. Default substring."),
    path: pathParam,
    types: z
      .array(z.string().min(1))
      .max(100)
      .optional()
      .describe('Resource type names, for example ["PackedScene"] or ["Texture2D"]. Subclasses match too.'),
    extensions: z
      .array(z.string().min(1))
      .max(100)
      .optional()
      .describe('File extensions without the dot, for example ["gd", "tscn"].'),
    limit: z.number().int().min(1).max(1000).default(100).describe("Most matches to return (1 to 1000). Default 100."),
    include_hidden: includeHidden,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("search_files", args),
});

export const searchInFiles = defineTool({
  name: "search_in_files",
  toolset: "core",
  status: "stable",
  title: "Search text in files",
  description:
    "Searches the contents of project text files, line by line. Plain text by default (case-insensitive); " +
    "set regex for a PCRE2 regular expression, case_sensitive and whole_word as needed. Searches files with " +
    "the given extensions (default gd, cs, tscn, tres, gdshader, gdshaderinc, cfg, godot, json, md, txt); " +
    "files over 2 MB and files that are not valid UTF-8 are skipped and counted in skipped. Result: " +
    "{matches: [{path, line, column, text, text_truncated?, before?, after?}], files_searched, files_matched, " +
    "skipped, truncated}. line and column are 1-based; several matches on one line give one result at the " +
    "first. text is cut to 400 characters. Use it to find where a function, node, signal or setting is used.",
  input: z.object({
    query: z.string().min(1).describe("Text to find, or a regular expression when regex is true."),
    regex: z.boolean().default(false).describe("Treat query as a PCRE2 regular expression. Default false."),
    case_sensitive: z.boolean().default(false).describe("Match case. Default false."),
    whole_word: z.boolean().default(false).describe("Only match whole words. Default false."),
    path: pathParam,
    extensions: z
      .array(z.string().min(1))
      .max(100)
      .optional()
      .describe(
        "File extensions to search, without the dot. Default: gd, cs, tscn, tres, gdshader, gdshaderinc, cfg, " +
          "godot, json, md, txt. An empty array searches every file.",
      ),
    context_lines: z
      .number()
      .int()
      .min(0)
      .max(5)
      .default(0)
      .describe("Lines of context before and after each match (0 to 5). Default 0."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Most matches to return (1 to 2000). Default 200."),
    include_hidden: includeHidden,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: async (args, ctx) => ctx.editor.call<Record<string, unknown>>("search_in_files", args),
});
