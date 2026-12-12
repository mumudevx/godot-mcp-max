import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

/**
 * Reads the shader template and VFX recipe library from the addon's data
 * files (addons/godot_mcp_max/vfx/shaders/*.gdshader and vfx/recipes/*.json),
 * the same files the editor plugin builds from, so the list tools need no
 * editor. A template is a plain shader that starts with a JSON block comment
 * (`/* @template {...} *\/`); its parameters are its uniforms, with the
 * `/** ... *\/` comment above each as the description.
 */

export interface TemplateParam {
  name: string;
  type: string;
  hint?: string;
  default: unknown;
  range?: [number, number];
  description: string;
  texture?: Record<string, unknown>;
}

export interface ShaderTemplate {
  name: string;
  title: string;
  category: string;
  shader_type: string;
  for: string;
  description: string;
  params: TemplateParam[];
  needs: string[];
  renderers: Record<string, string>;
  renderer_notes?: string;
  fallback?: Record<string, string>;
  works_with: string[];
  slot?: string;
  post_method?: string;
}

export interface RecipePart {
  name: string;
  kind: string;
  role: string;
  shader?: string;
  optional?: string;
}

export interface VfxRecipe {
  name: string;
  title: string;
  category: string;
  dimension: string;
  description: string;
  one_shot: boolean;
  duration: number;
  parts: RecipePart[];
  params: Array<Record<string, unknown>>;
  renderers: Record<string, string>;
  renderer_notes?: string;
  palette: string[];
}

const here = path.dirname(fileURLToPath(import.meta.url));
/** The addon next to the server in this repository (server/src/tools or server/dist/tools). */
export const BUNDLED_LIBRARY = path.resolve(here, "..", "..", "..", "addons", "godot_mcp_max", "vfx");

/**
 * The library folder to read: the project's copy of the addon when there is
 * one (what the editor builds from), else the copy next to the server.
 */
export function libraryDir(projectDir: (() => string) | undefined): string {
  if (projectDir) {
    try {
      const candidate = path.join(projectDir(), "addons", "godot_mcp_max", "vfx");
      if (fs.existsSync(path.join(candidate, "shaders"))) return candidate;
    } catch {
      // No project found: use the bundled library.
    }
  }
  return BUNDLED_LIBRARY;
}

const MARKER = "/* @template";

const hex2 = (v: number): string =>
  Math.max(0, Math.min(255, Math.round(v * 255)))
    .toString(16)
    .padStart(2, "0");

/** A uniform default as the list tools report it: numbers, booleans, arrays, colours as "#rrggbbaa". */
export function parseDefault(text: string | undefined, type: string, hints: string): unknown {
  if (text === undefined) return null;
  const t = text.trim();
  if (type === "bool") return t === "true" ? true : t === "false" ? false : null;
  if (type === "float" || type === "int" || type === "uint") {
    const n = Number.parseFloat(t.replace(/[uf]$/, ""));
    return Number.isFinite(n) ? (type === "float" ? n : Math.trunc(n)) : null;
  }
  const match = /^[a-z0-9]+\s*\((.*)\)$/s.exec(t);
  if (!match) return null;
  const size = Number.parseInt(type.slice(-1), 10);
  let values = match[1]!.split(",").map((part) => Number.parseFloat(part.trim()));
  if (values.some((v) => !Number.isFinite(v))) return null;
  if (values.length === 1 && size > 1) values = new Array<number>(size).fill(values[0]!);
  if (/source_color/.test(hints) && (size === 3 || size === 4)) {
    const [r, g, b, a = 1] = values;
    if ([r, g, b].every((v) => v! >= 0 && v! <= 1)) return `#${hex2(r!)}${hex2(g!)}${hex2(b!)}${hex2(a)}`;
    return [r, g, b, a];
  }
  return values;
}

/** Parses a template file. Throws when its JSON block is missing or broken. */
export function parseTemplate(name: string, text: string): ShaderTemplate {
  const start = text.indexOf(MARKER);
  const end = text.indexOf("*/", start);
  if (start < 0 || end < 0) throw new Error(`The template ${name} has no ${MARKER} block.`);
  const meta = JSON.parse(text.slice(start + MARKER.length, end)) as Record<string, unknown>;
  const shaderType = /^\s*shader_type\s+(\w+)\s*;/m.exec(text)?.[1] ?? "";
  const lines = text.split("\n");
  const textures = (meta.textures ?? {}) as Record<string, Record<string, unknown>>;
  const params: TemplateParam[] = [];
  const uniform = /^\s*uniform\s+(?:(?:lowp|mediump|highp)\s+)?(\w+)\s+(\w+)\s*(?::\s*([^=;]+?))?\s*(?:=\s*([^;]+?))?\s*;/;
  lines.forEach((line, index) => {
    const m = uniform.exec(line);
    if (!m) return;
    const [, type, uniformName, hints = "", defaultText] = m;
    // The engine fills the screen, depth and normal buffers: not parameters.
    if (/hint_(screen|depth|normal_roughness)_texture/.test(hints)) return;
    const param: TemplateParam = {
      name: uniformName!,
      type: type!,
      default: parseDefault(defaultText, type!, hints),
      description: docComment(lines, index),
    };
    if (hints.trim()) param.hint = hints.trim().replace(/\s+/g, " ");
    const range = /hint_range\(\s*([-\d.e]+)\s*,\s*([-\d.e]+)/.exec(hints);
    if (range) param.range = [Number.parseFloat(range[1]!), Number.parseFloat(range[2]!)];
    if (textures[uniformName!]) param.texture = textures[uniformName!];
    params.push(param);
  });
  const post = meta.post as { method?: string } | undefined;
  const template: ShaderTemplate = {
    name,
    title: String(meta.title ?? name),
    category: String(meta.category ?? ""),
    shader_type: shaderType,
    for: String(meta.for ?? "3d"),
    description: String(meta.description ?? ""),
    params,
    needs: (meta.needs ?? []) as string[],
    renderers: (meta.renderers ?? {}) as Record<string, string>,
    works_with: (meta.works_with ?? []) as string[],
  };
  if (meta.renderer_notes) template.renderer_notes = String(meta.renderer_notes);
  if (meta.fallback) template.fallback = meta.fallback as Record<string, string>;
  if (meta.slot) template.slot = String(meta.slot);
  if (post?.method) template.post_method = post.method;
  return template;
}

/** The text of a /** *\/ comment ending on the line before index, as one line. */
function docComment(lines: string[], index: number): string {
  let i = index - 1;
  if (i < 0 || !lines[i]!.trim().endsWith("*/")) return "";
  const parts: string[] = [];
  while (i >= 0) {
    const raw = lines[i]!.trim();
    const done = raw.startsWith("/**");
    const text = raw.replace(/^\/\*\*/, "").replace(/\*\/$/, "").replace(/^\*/, "").trim();
    if (text) parts.unshift(text);
    if (done) break;
    i -= 1;
  }
  return parts.join(" ");
}

const COMMON_PARAMS = (recipe: Record<string, unknown>): Array<Record<string, unknown>> => {
  const palette = (recipe.palette ?? ["#ffffff"]) as string[];
  return [
    {
      name: "scale",
      type: "float",
      default: recipe.default_scale ?? 1,
      description: "Size factor of the whole effect: sizes, distances, speeds, light ranges.",
    },
    { name: "color", type: "color", default: palette[0], description: "Main colour; every layer turns by the same hue step (greys and whites stay)." },
    { name: "colors", type: "color[]", default: palette, description: "Palette colours in order; each layer follows its palette entry." },
    { name: "intensity", type: "float", default: 1, description: "Brightness factor: light energy, glow and additive particles." },
    {
      name: "duration",
      type: "float",
      default: recipe.duration ?? 1,
      description: "Seconds the effect lasts (one-shot) or its particles live (looping).",
    },
    { name: "amount", type: "float", default: 1, description: "Factor on the particle counts." },
  ];
};

/** Parses a recipe file. */
export function parseRecipe(name: string, text: string): VfxRecipe {
  const raw = JSON.parse(text) as Record<string, unknown>;
  const layers = (raw.layers ?? []) as Array<Record<string, unknown>>;
  const parts: RecipePart[] = layers.map((layer) => {
    const part: RecipePart = { name: String(layer.name), kind: String(layer.kind), role: String(layer.role ?? layer.kind) };
    if (layer.shader) part.shader = String(layer.shader);
    if (layer.if) part.optional = String(layer.if);
    return part;
  });
  if (raw.animation) parts.push({ name: "AnimationPlayer", kind: "animation", role: "animation" });
  const recipe: VfxRecipe = {
    name,
    title: String(raw.title ?? name),
    category: String(raw.category ?? ""),
    dimension: String(raw.dimension ?? "3d"),
    description: String(raw.description ?? ""),
    one_shot: raw.one_shot === true,
    duration: Number(raw.duration ?? 1),
    parts,
    params: [...COMMON_PARAMS(raw), ...((raw.params ?? []) as Array<Record<string, unknown>>)],
    renderers: (raw.renderers ?? {}) as Record<string, string>,
    palette: (raw.palette ?? []) as string[],
  };
  if (raw.renderer_notes) recipe.renderer_notes = String(raw.renderer_notes);
  return recipe;
}

function listFiles(dir: string, extension: string): string[] {
  if (!fs.existsSync(dir)) return [];
  return fs
    .readdirSync(dir)
    .filter((file) => file.endsWith(extension))
    .map((file) => file.slice(0, -extension.length))
    .sort();
}

export function readTemplates(library: string): ShaderTemplate[] {
  const dir = path.join(library, "shaders");
  return listFiles(dir, ".gdshader").map((name) => parseTemplate(name, fs.readFileSync(path.join(dir, `${name}.gdshader`), "utf8")));
}

export function readRecipes(library: string): VfxRecipe[] {
  const dir = path.join(library, "recipes");
  return listFiles(dir, ".json").map((name) => parseRecipe(name, fs.readFileSync(path.join(dir, `${name}.json`), "utf8")));
}
