import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/** Forwards the validated arguments to the editor method of the same name. */
const handler =
  (method: string) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args);

const since = z
  .number()
  .int()
  .min(0)
  .default(0)
  .describe("Cursor: the next value of an earlier call. Only newer entries are returned. Default 0 (all).");

const SOURCES =
  "source \"editor\" is everything the editor process logs (prints, warnings, script and engine errors with " +
  "file and line). source \"game\" is the output of the game the editor runs, read from the game's log file " +
  "(debug/file_logging, on by default for desktop): prints, warnings, errors and script errors with their " +
  "script location; game_log is \"unavailable\" when file logging is off.";

export const getOutputLog = defineTool({
  name: "get_output_log",
  toolset: "editor",
  status: "stable",
  title: "Read the output log",
  description:
    "Reads the editor's output log, oldest first. Pass next from the previous call as since to get only what " +
    "is new. kinds filters message, warning and error; contains filters by text (case-insensitive). When more " +
    "entries match than limit, tail (default true) returns the newest ones; with tail false the oldest, and " +
    "next then continues after the last returned entry. dropped counts entries after since that the ring " +
    "buffer (2000 entries) no longer holds. " +
    SOURCES +
    " Result: {entries: [{seq, time (Unix ms), kind, source, text, file?, line?, function?}], next, truncated, " +
    "dropped, game_log}.",
  input: z.object({
    since,
    kinds: z.array(z.enum(["message", "warning", "error"])).min(1).optional().describe("Kinds to return. Default: all."),
    source: z.enum(["editor", "game", "all"]).default("all").describe("Where the entries come from. Default all."),
    contains: z.string().optional().describe("Only entries whose text contains this (case-insensitive)."),
    limit: z.number().int().min(1).max(2000).default(200).describe("Maximum entries (1 to 2000, default 200)."),
    tail: z.boolean().default(true).describe("Over the limit, return the newest entries. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_output_log"),
});

export const getEditorErrors = defineTool({
  name: "get_editor_errors",
  toolset: "editor",
  status: "stable",
  title: "Read editor and game errors",
  description:
    "Errors (and warnings unless include_warnings is false) from the editor and the running game, with the " +
    "script file, line, function and GDScript stack when the engine gave them. Identical consecutive entries " +
    "are folded into one with count. Pass next as since to see only new errors. Over the limit the newest are " +
    "returned. " +
    SOURCES +
    " Result: {errors: [{seq, time, kind, source, text, file?, line?, function?, stack?, count}], next, " +
    "truncated, dropped}.",
  input: z.object({
    since,
    include_warnings: z.boolean().default(true).describe("Include warnings. Default true."),
    limit: z.number().int().min(1).max(2000).default(100).describe("Maximum entries (1 to 2000, default 100)."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_editor_errors"),
});

export const clearOutput = defineTool({
  name: "clear_output",
  toolset: "editor",
  status: "stable",
  title: "Clear the output log",
  description:
    "Clears the log the log tools read, so later calls with since 0 start after this point, and clears the " +
    "editor's Output panel (panel_cleared false when the panel could not be cleared). Result: " +
    "{cleared_entries, panel_cleared, next}.",
  input: z.object({}),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("clear_output"),
});

export const EDITOR_TOOLS = [getOutputLog, getEditorErrors, clearOutput];
