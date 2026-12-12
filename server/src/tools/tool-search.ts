import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { TOOLSET_PURPOSES } from "../profiles.js";
import { defineTool, type ToolDefinition } from "./manifest.js";
import { PassThroughResult } from "./results.js";
import { switchOf } from "./toolsets.js";

/*
 * Tool search without a model: every tool of the manifest is indexed by its
 * name, title, description, parameter names and descriptions, toolset name
 * and toolset purpose. A query is cut into words, stop words are dropped,
 * words are stemmed (plurals, -ing, -ed) and expanded with a small domain
 * synonym table; each word scores the weight of the best field it appears
 * in, times how rare it is across the manifest. Exact and prefix name
 * matches come first.
 */

/** Field weights: where a query word is found counts this much. */
const WEIGHTS = {
  name: 3,
  title: 2.5,
  summary: 1.5,
  toolset: 1.5,
  params: 1,
  purpose: 0.8,
  description: 0.6,
  paramText: 0.4,
  keywords: 1.2,
} as const;
type Field = keyof typeof WEIGHTS;
const FIELDS = Object.keys(WEIGHTS) as Field[];
const RARITY_FIELDS: readonly Field[] = ["name", "title", "summary", "params", "keywords", "toolset"];

/** A synonym match counts this share of a direct match; a word-prefix match that share. */
const SYNONYM_FACTOR = 0.7;
const PREFIX_FACTOR = 0.6;
/** A word found in more than one field adds this share of the other fields' weights. */
const SPREAD_FACTOR = 0.3;

/** Always-listed tools about tools: found by name only, so their own examples do not match task words. */
const META_TOOLS = new Set(["find_tools", "call_tool"]);

const STOP_WORDS = new Set(
  (
    "a an the how do does did i i'd i'm to my me mine make made can could would should will shall is are was were be been " +
    "being it its it's this that these those what which who whom where when why want wants need needs please some any " +
    "of in on for with and or from by as at into onto about there their them they we you your our us so then than just " +
    "also way like let lets help tool tools something thing things ways able use using via one"
  ).split(" "),
);

/** Words that look inflected but are not. */
const KEEP = new Set(["string", "thing", "ring", "spring", "bring", "wing", "nothing", "something", "everything", "during", "ceiling", "embed", "bed", "red", "shed", "need", "speed", "seed", "feed", "rigged"]);

/** Simple English stemming: plurals, -ing and -ed, and a trailing e. */
export function stem(word: string): string {
  let w = word.toLowerCase();
  if (w.length <= 3 || KEEP.has(w) || /\d/.test(w)) return w;
  const undouble = (b: string): string => (/([b-df-hj-km-np-rtv-y])\1$/.test(b) ? b.slice(0, -1) : b);
  // Plurals first, so "settings" and "setting" end the same.
  if (w.endsWith("ies") && w.length > 4) w = w.slice(0, -3) + "y";
  else if (/(ches|shes|xes|sses|zes)$/.test(w)) w = w.slice(0, -2);
  else if (w.endsWith("s") && !/(ss|us|is)$/.test(w)) w = w.slice(0, -1);
  if (KEEP.has(w)) return w;
  if (w.endsWith("ing") && w.length > 5) w = undouble(w.slice(0, -3));
  else if (w.endsWith("ed") && w.length > 4 && !w.endsWith("eed")) w = undouble(w.slice(0, -2));
  if (w.endsWith("e") && w.length > 3) w = w.slice(0, -1);
  return w;
}

/** Lower-case words of a text; snake_case, camelCase and paths split into words. */
export function words(text: string): string[] {
  return text
    .replace(/([a-z])([A-Z])/g, "$1 $2")
    .toLowerCase()
    .split(/[^a-z0-9']+/)
    .map((w) => w.replace(/^'+|'+$/g, ""))
    .filter((w) => w.length > 0);
}

/** Stemmed words of a text with stop words dropped. */
export function terms(text: string): string[] {
  return words(text)
    .filter((w) => !STOP_WORDS.has(w))
    .map(stem);
}

/**
 * Domain synonyms: each line is a group of words that mean about the same in
 * a Godot project. A query word matches the other words of its groups at
 * SYNONYM_FACTOR.
 */
const SYNONYM_GROUPS: readonly string[] = [
  "light lighting lamp illuminate sun sunlight",
  "shader material gdshader",
  "particle particles vfx effect fx emitter",
  "anim animation animate animated keyframe",
  "test tests testing assert assertion playtest",
  "screenshot capture image picture render snapshot",
  "export build",
  "outline silhouette edge",
  "flash blink",
  "tile tilemap tileset tiles",
  "paint draw fill",
  "joystick thumbstick touch",
  "unused orphan orphaned dead",
  "sound audio music sfx",
  "collision collide collider hitbox",
  "navigation pathfinding navmesh",
  "ui hud gui interface",
  "menu button",
  "script code gdscript",
  "run play launch",
  "delete remove erase",
  "find search locate lookup grep",
  "text word content",
  "all many every each bulk multiple",
  "statistics stats count size big large",
  "spark sparks sparkle",
  "setting settings config configuration option",
  "error errors warning crash",
  "log output console print",
  "view views side sides angle",
  "turntable orbit rotate spin",
  "performance fps framerate profiler",
  "speed slowmo slow fast timescale",
  "theme style skin",
  "mesh model geometry",
  "signal signals event",
  "autoload singleton global",
  "statistics stats count",
  "dependency dependencies depend",
  "reference references refer usage",
  "camera viewpoint",
  "key keyboard keypress",
  "mouse click cursor",
  "record recording replay",
  "unit gut",
  "folder directory",
  "file files path",
  "fire flame burn torch",
  "explosion explode blast",
  "rain snow weather fog",
  "glow bloom emissive",
  "water ocean wave",
  "post fullscreen screen",
  "texture sprite",
  "uid id",
  "bus mixer",
  "layer mask",
  "ik inverse kinematics",
  "state machine fsm",
  "complexity complex heavy",
  "circular cycle cycles loop",
  "project game",
  "rename name",
  "instance instantiate prefab",
  "property properties value field",
  "hit damage",
  "enemy character player npc",
];

const SYNONYMS: ReadonlyMap<string, readonly string[]> = (() => {
  const map = new Map<string, Set<string>>();
  for (const line of SYNONYM_GROUPS) {
    const group = [...new Set(line.split(" ").map(stem))];
    for (const w of group) {
      const set = map.get(w) ?? new Set<string>();
      for (const other of group) if (other !== w) set.add(other);
      map.set(w, set);
    }
  }
  return new Map([...map].map(([k, v]) => [k, [...v]]));
})();

/** The first sentence of a description. */
export function firstSentence(text: string): string {
  const re = /[.!?](\s|$)/g;
  let match: RegExpExecArray | null;
  while ((match = re.exec(text)) !== null) {
    const before = text.slice(0, match.index + 1);
    if (/\b(e\.g|i\.e|etc|vs)\.$/i.test(before)) continue;
    return before.trim();
  }
  return text.trim();
}

function describedText(schema: unknown): string {
  let current = schema as { description?: string; unwrap?: () => unknown } | undefined;
  for (let i = 0; i < 4 && current; i++) {
    if (typeof current.description === "string") return current.description;
    current = typeof current.unwrap === "function" ? (current.unwrap() as typeof current) : undefined;
  }
  return "";
}

interface IndexedTool {
  tool: ToolDefinition;
  fields: Record<Field, Set<string>>;
  /** Raw words of the name and title, for prefix matches. */
  heads: string[];
}

export interface SearchIndex {
  tools: IndexedTool[];
  /** Inverse document frequency of each term. */
  idf: Map<string, number>;
}

/** Builds the search index of a list of tools. */
export function buildSearchIndex(tools: readonly ToolDefinition[]): SearchIndex {
  const indexed: IndexedTool[] = tools.map((tool) => {
    const summary = firstSentence(tool.description);
    const shape = tool.input.shape as Record<string, unknown>;
    const fields: Record<Field, Set<string>> = {
      name: new Set(terms(tool.name)),
      title: new Set(terms(tool.title)),
      summary: new Set(terms(summary)),
      toolset: new Set(terms(tool.toolset)),
      params: new Set(Object.keys(shape).flatMap(terms)),
      purpose: new Set(terms(TOOLSET_PURPOSES[tool.toolset] ?? "")),
      description: new Set(terms(tool.description)),
      paramText: new Set(Object.values(shape).flatMap((s) => terms(describedText(s)))),
      keywords: new Set((tool.keywords?.() ?? []).flatMap(terms)),
    };
    if (META_TOOLS.has(tool.name)) for (const field of FIELDS) if (field !== "name") fields[field].clear();
    return { tool, fields, heads: [...words(tool.name), ...words(tool.title)] };
  });
  // Rarity counts the fields that say what a tool is for, not the long
  // descriptions, where common words such as "file" appear almost everywhere.
  // A word that is only in descriptions counts its description documents.
  const strong = new Map<string, number>();
  const weak = new Map<string, number>();
  for (const entry of indexed) {
    const inStrong = new Set<string>();
    const inAny = new Set<string>();
    for (const field of FIELDS) {
      for (const t of entry.fields[field]) {
        inAny.add(t);
        if (RARITY_FIELDS.includes(field)) inStrong.add(t);
      }
    }
    for (const t of inStrong) strong.set(t, (strong.get(t) ?? 0) + 1);
    for (const t of inAny) weak.set(t, (weak.get(t) ?? 0) + 1);
  }
  const n = Math.max(indexed.length, 1);
  const idf = new Map<string, number>();
  for (const [t, count] of weak) idf.set(t, Math.log(1 + n / (strong.get(t) ?? count)));
  return { tools: indexed, idf };
}

const INDEX_CACHE = new WeakMap<readonly ToolDefinition[], SearchIndex>();

function indexOf(tools: readonly ToolDefinition[]): SearchIndex {
  let index = INDEX_CACHE.get(tools);
  if (!index) {
    index = buildSearchIndex(tools);
    INDEX_CACHE.set(tools, index);
  }
  return index;
}

export interface SearchHit {
  tool: ToolDefinition;
  score: number;
}

/** The weight of the best field a term is in, plus a share of the other fields it is in. */
function fieldWeight(entry: IndexedTool, term: string): number {
  let best = 0;
  let sum = 0;
  for (const field of FIELDS) {
    if (!entry.fields[field].has(term)) continue;
    best = Math.max(best, WEIGHTS[field]);
    sum += WEIGHTS[field];
  }
  return best + SPREAD_FACTOR * (sum - best);
}

/** Score of one query term in one tool: direct, synonym, then word-prefix matches. */
function termScore(index: SearchIndex, entry: IndexedTool, term: string): number {
  const rarity = (t: string): number => index.idf.get(t) ?? Math.log(1 + index.tools.length);
  let score = fieldWeight(entry, term) * rarity(term);
  for (const synonym of SYNONYMS.get(term) ?? []) {
    score = Math.max(score, fieldWeight(entry, synonym) * SYNONYM_FACTOR * rarity(synonym));
  }
  if (score === 0 && term.length >= 3) {
    // "anim" finds animation, "tilemap" finds tilemap_set_cell's words.
    for (const head of entry.heads) {
      if (head.length > term.length && head.startsWith(term)) {
        score = Math.max(score, WEIGHTS.name * PREFIX_FACTOR * rarity(stem(head)));
      }
    }
  }
  return score;
}

/**
 * Ranks the tools for a query. Returns the tools that match at all, best
 * first; ties keep manifest order.
 */
export function searchTools(tools: readonly ToolDefinition[], query: string, options: { toolset?: string } = {}): SearchHit[] {
  const index = indexOf(tools);
  const queryTerms = [...new Set(terms(query))];
  const asName = query.trim().toLowerCase().replace(/[\s-]+/g, "_");
  const hits: Array<SearchHit & { order: number }> = [];
  index.tools.forEach((entry, order) => {
    if (options.toolset !== undefined && entry.tool.toolset !== options.toolset) return;
    let score = 0;
    const name = entry.tool.name;
    if (asName.length > 0) {
      if (name === asName) score += 100;
      else if (asName.length >= 3 && name.startsWith(asName)) score += 40;
      else if (asName.length >= 4 && name.includes(asName)) score += 20;
    }
    if (queryTerms.length > 0) {
      let sum = 0;
      let matched = 0;
      for (const term of queryTerms) {
        const s = termScore(index, entry, term);
        if (s > 0) matched++;
        sum += s;
      }
      // Tools that match more of the query's words rank higher.
      score += sum * Math.sqrt(matched / queryTerms.length);
    }
    if (score > 0) hits.push({ tool: entry.tool, score, order });
  });
  hits.sort((a, b) => b.score - a.score || a.order - b.order);
  return hits.map(({ tool, score }) => ({ tool, score }));
}

function editDistance(a: string, b: string): number {
  const prev = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    let diag = prev[0]!;
    prev[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const up = prev[j]!;
      prev[j] = Math.min(prev[j]! + 1, prev[j - 1]! + 1, diag + (a[i - 1] === b[j - 1] ? 0 : 1));
      diag = up;
    }
  }
  return prev[b.length]!;
}

/** The tool names nearest to a name that does not exist: close spellings first, then search matches. */
export function nearestNames(tools: readonly ToolDefinition[], name: string, count = 5): string[] {
  const wanted = name.trim().toLowerCase();
  const close = tools
    .map((t) => ({ name: t.name, d: editDistance(wanted, t.name) }))
    .filter((c) => c.d <= Math.max(2, Math.floor(wanted.length / 4)))
    .sort((a, b) => a.d - b.d)
    .map((c) => c.name);
  const searched = searchTools(tools, name).map((h) => h.tool.name);
  return [...new Set([...close, ...searched])].slice(0, count);
}

/** The JSON Schema of a tool's input, as tools/list shows it. */
export function inputJsonSchema(tool: ToolDefinition): Record<string, unknown> {
  const schema = z.toJSONSchema(tool.input, { target: "draft-7", io: "input" }) as Record<string, unknown>;
  const { $schema: _dialect, ...rest } = schema;
  return rest;
}

const QUERY_EXAMPLES = '{"query": "outline shader"}, {"query": "paint tiles"}, {"query": "run my GUT tests"}, {"query": "tilemap_"}';

export const findTools = defineTool({
  name: "find_tools",
  toolset: "core",
  status: "stable",
  title: "Find tools",
  description:
    "Searches every tool of the server, listed in this session or not, by what it does: pass words about the task " +
    '("make the enemy flash white when hit", "paint tiles", "export a pck") or a tool name or part of one ' +
    '("tilemap_"). Ranks without a model: name matches first, then words in titles, descriptions and parameter ' +
    "names, with plurals, -ing and -ed forms and domain synonyms (light/lamp, shader/material, particle/vfx, " +
    "screenshot/capture, export/build). toolset limits the search to one toolset; include_enabled: false leaves out " +
    "tools that are already listed. enable: true turns on the toolsets of the returned tools in the same call (the " +
    "server then sends notifications/tools/list_changed). schema: true adds each tool's input_schema, so a client " +
    "whose tool list does not refresh can call it with call_tool. Runs in the server; needs no editor. Result: " +
    "{tools: [{name, toolset, enabled, title, description (first sentence), score, input_schema?}], total (all " +
    "matches), enabled_now? (toolsets this call turned on), tools_before?, tools_after?, hint}.",
  input: z.object({
    query: z
      .string()
      .max(300)
      .optional()
      .describe('What you want to do, in plain words, or a tool name or part of one, e.g. "outline shader" or "tilemap_".'),
    toolset: z.string().min(1).optional().describe("Search only this toolset, e.g. \"vfx\"."),
    limit: z.number().int().min(1).max(30).default(8).describe("Most tools to return (1 to 30)."),
    enable: z.boolean().default(false).describe("Turn on the toolsets of the returned tools that are off."),
    include_enabled: z.boolean().default(true).describe("Also return tools that are already listed."),
    schema: z.boolean().default(false).describe("Add each returned tool's input_schema."),
  }),
  handler: async (args, ctx) => {
    const sw = switchOf(ctx);
    const catalogue = sw.catalogue();
    const query = args.query?.trim() ?? "";
    if (terms(query).length === 0) {
      throw new GodotError(
        "invalid_params",
        "find_tools needs a query: words about what you want to do, or a tool name or part of one.",
        `For example ${QUERY_EXAMPLES}.`,
      );
    }
    if (args.toolset !== undefined && !catalogue.some((t) => t.toolset === args.toolset)) {
      const known = sw.list().map((t) => t.name);
      throw new GodotError("invalid_params", `Unknown toolset "${args.toolset}".`, `Known toolsets: ${known.join(", ")}.`, { known });
    }
    let hits = searchTools(catalogue, query, args.toolset !== undefined ? { toolset: args.toolset } : {});
    if (!args.include_enabled) hits = hits.filter((h) => !sw.listed(h.tool.name));
    const total = hits.length;
    const top = hits.slice(0, args.limit);

    const out: Record<string, unknown> = {};
    if (args.enable) {
      const off = [...new Set(top.filter((h) => !sw.listed(h.tool.name)).map((h) => h.tool.toolset))];
      const change = sw.apply({ enable: off, disable: [] });
      out.enabled_now = change.enabled;
      out.tools_before = change.tools_before;
      out.tools_after = change.tools_after;
    }
    const tools = top.map((h) => ({
      name: h.tool.name,
      toolset: h.tool.toolset,
      enabled: sw.listed(h.tool.name),
      title: h.tool.title,
      description: firstSentence(h.tool.description),
      score: Math.round(h.score * 100) / 100,
      ...(args.schema ? { input_schema: inputJsonSchema(h.tool) } : {}),
    }));
    const offToolsets = [...new Set(tools.filter((t) => !t.enabled).map((t) => t.toolset))];
    let hint: string;
    if (tools.length === 0) {
      hint =
        "Nothing matched. Try other words for the task, part of a tool name, or list_toolsets for every toolset and what it is for.";
    } else if (offToolsets.length > 0) {
      hint =
        `Tools marked enabled: false are not listed yet. Load them with enable_toolsets {"enable": [${offToolsets.map((t) => JSON.stringify(t)).join(", ")}]}, ` +
        "or repeat this call with \"enable\": true. If your tool list does not refresh, call a tool with call_tool " +
        '{"name", "arguments"} (schema: true here gives its input schema).';
    } else {
      hint = "Every tool here is listed; call it directly (or through call_tool).";
    }
    return { tools, total, ...out, hint };
  },
});

export const callTool = defineTool({
  name: "call_tool",
  toolset: "core",
  status: "stable",
  title: "Call any tool by name",
  description:
    "Calls any tool of the server by name, listed in this session or not: when the tool's toolset is off, it is " +
    "turned on first (as enable_toolsets would, with notifications/tools/list_changed), then arguments are " +
    "validated against that tool's input schema and the tool runs. For clients that do not re-read the tool list " +
    "after it changes: find_tools with schema: true gives the input schema to fill in. Returns exactly what the tool " +
    "returns, errors included. An unknown name is refused with not_found and the nearest names. Result: the called " +
    "tool's result.",
  input: z.object({
    name: z.string().min(1).describe('The tool to call, e.g. "create_vfx".'),
    arguments: z.record(z.string(), z.unknown()).optional().describe("The tool's arguments, as its input schema describes them."),
  }),
  handler: async (args, ctx) => {
    const sw = switchOf(ctx);
    if (!ctx.callTool) throw new GodotError("internal", "This server was built without call_tool support.");
    if (args.name === "call_tool") {
      throw new GodotError("invalid_params", "call_tool cannot call itself.", "Pass the name of the tool you want to run.");
    }
    const tool = sw.catalogue().find((t) => t.name === args.name);
    if (!tool) {
      const nearest = nearestNames(sw.catalogue(), args.name);
      throw new GodotError(
        "not_found",
        `No tool named "${args.name}".`,
        (nearest.length > 0 ? `Nearest names: ${nearest.join(", ")}. ` : "") +
          `find_tools {"query": "<what you want to do>"} searches every tool.`,
        { nearest },
      );
    }
    if (!sw.listed(tool.name)) sw.apply({ enable: [tool.toolset], disable: [] });
    return new PassThroughResult(await ctx.callTool(tool.name, args.arguments ?? {}));
  },
});

export const TOOL_SEARCH_TOOLS = [findTools, callTool];
