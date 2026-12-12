import fs from "node:fs";
import path from "node:path";
import { GodotError } from "../bridge/errors.js";
import { parseConfigFile, ConfigFileError, type ConfigValue } from "./config-file.js";
import { isSecretOption } from "./mask.js";

/**
 * The one reader of export_presets.cfg (the export tools use it, and the
 * analysis tools send what it read to the editor) and of
 * .godot/export_credentials.cfg.
 *
 * export_presets.cfg has a [preset.N] section per preset (name, platform,
 * runnable, dedicated_server, custom_features, export_filter,
 * include_filter, exclude_filter, export_path, export_files, patches,
 * encryption filters, script_export_mode, ...) and a [preset.N.options]
 * section with the platform's options. The editor keeps credentials
 * (keystore passwords, the script encryption key, ...) out of that file, in
 * .godot/export_credentials.cfg, under the same section names. Values from
 * the credentials file are never returned.
 */

export const PRESETS_FILE = "export_presets.cfg";
export const CREDENTIALS_FILE = path.join(".godot", "export_credentials.cfg");

export interface ExportPreset {
  index: number;
  name: string;
  platform: string;
  runnable: boolean;
  dedicated_server: boolean;
  custom_features: string;
  export_filter: string;
  include_filter: string;
  exclude_filter: string;
  export_path: string;
  export_files: string[];
  patches: string[];
  /** Every key of [preset.N]. */
  values: Map<string, ConfigValue>;
  /** Every key of [preset.N.options]. */
  options: Map<string, ConfigValue>;
}

export interface PresetsFile {
  path: string;
  exists: boolean;
  presets: ExportPreset[];
}

export interface Credentials {
  exists: boolean;
  /** Keys set per preset index: in [preset.N] and in [preset.N.options]. */
  byIndex: Map<number, { preset: Map<string, boolean>; options: Map<string, boolean> }>;
}

const str = (value: ConfigValue | undefined, fallback = ""): string => (typeof value === "string" ? value : value === undefined || value === null ? fallback : String(value));
const bool = (value: ConfigValue | undefined): boolean => value === true;
const strings = (value: ConfigValue | undefined): string[] => (Array.isArray(value) ? value.filter((v): v is string => typeof v === "string") : []);

function readConfig(file: string) {
  try {
    return parseConfigFile(fs.readFileSync(file, "utf8"));
  } catch (error) {
    if (error instanceof ConfigFileError) {
      throw new GodotError("invalid_file", `${file} cannot be read: ${error.message}.`, "Fix the file, or save the presets again in the editor's Export dialog.");
    }
    throw error;
  }
}

/** Reads export_presets.cfg of a project; exists: false when there is none. */
export function readExportPresets(projectDir: string): PresetsFile {
  const file = path.join(projectDir, PRESETS_FILE);
  if (!fs.existsSync(file)) return { path: file, exists: false, presets: [] };
  const sections = readConfig(file);
  const presets: ExportPreset[] = [];
  for (const [name, values] of sections) {
    const m = /^preset\.(\d+)$/.exec(name);
    if (!m) continue;
    const index = Number(m[1]);
    presets.push({
      index,
      name: str(values.get("name"), name),
      platform: str(values.get("platform")),
      runnable: bool(values.get("runnable")),
      dedicated_server: bool(values.get("dedicated_server")),
      custom_features: str(values.get("custom_features")),
      export_filter: str(values.get("export_filter"), "all_resources"),
      include_filter: str(values.get("include_filter")),
      exclude_filter: str(values.get("exclude_filter")),
      export_path: str(values.get("export_path")),
      export_files: strings(values.get("export_files")),
      patches: strings(values.get("patches")),
      values,
      options: sections.get(`${name}.options`) ?? new Map(),
    });
  }
  presets.sort((a, b) => a.index - b.index);
  return { path: file, exists: true, presets };
}

/** Which credentials are set, per preset. Values are read only to tell empty from set. */
export function readCredentials(projectDir: string): Credentials {
  const file = path.join(projectDir, CREDENTIALS_FILE);
  const byIndex: Credentials["byIndex"] = new Map();
  if (!fs.existsSync(file)) return { exists: false, byIndex };
  let sections;
  try {
    sections = parseConfigFile(fs.readFileSync(file, "utf8"));
  } catch {
    return { exists: true, byIndex };
  }
  const isSet = (value: ConfigValue): boolean => !(value === null || value === "" || value === false);
  for (const [name, values] of sections) {
    const m = /^preset\.(\d+)(\.options)?$/.exec(name);
    if (!m) continue;
    const index = Number(m[1]);
    const entry = byIndex.get(index) ?? { preset: new Map<string, boolean>(), options: new Map<string, boolean>() };
    const target = m[2] ? entry.options : entry.preset;
    for (const [key, value] of values) target.set(key, isSet(value));
    byIndex.set(index, entry);
  }
  return { exists: true, byIndex };
}

/** A preset by name, or by index when given a number (or a string of digits that names none). */
export function findPreset(file: PresetsFile, which: string | number): ExportPreset {
  if (!file.exists) {
    throw new GodotError(
      "not_found",
      `The project has no ${PRESETS_FILE}.`,
      "Add an export preset in the editor (Project > Export > Add...), then call again.",
    );
  }
  const byName = typeof which === "string" ? file.presets.find((p) => p.name === which) : undefined;
  const byIndex =
    byName ?? (typeof which === "number" || /^\d+$/.test(which) ? file.presets.find((p) => p.index === Number(which)) : undefined);
  if (!byIndex) {
    throw new GodotError(
      "not_found",
      `No export preset ${JSON.stringify(which)}.`,
      `Presets: ${file.presets.map((p) => `${p.index} "${p.name}"`).join(", ") || "none"}.`,
    );
  }
  return byIndex;
}

/** What the analysis tools send to the editor: names, listed files and include filters. */
export function presetsForAnalysis(projectDir: string): Array<{ name: string; export_files: string[]; include_filter: string }> {
  let file: PresetsFile;
  try {
    file = readExportPresets(projectDir);
  } catch {
    return [];
  }
  return file.presets.map((p) => ({ name: p.name, export_files: p.export_files, include_filter: p.include_filter }));
}

export type ExportMode = "release" | "debug";

/** Platforms whose template file names are known. */
export const KNOWN_PLATFORMS = ["Linux", "Windows Desktop", "macOS", "Web", "Android", "iOS", "visionOS"];

/**
 * The template files a release or debug export of the preset needs (names
 * as Godot 4.7 looks for them), or null for a platform this table does not
 * know. A custom template set in the preset's options replaces the file.
 */
export function requiredTemplates(preset: ExportPreset, mode: ExportMode): { files: string[]; custom?: string } | null {
  const custom = str(preset.options.get(`custom_template/${mode}`));
  if (custom) return { files: [], custom };
  const option = (key: string): ConfigValue | undefined => preset.options.get(key);
  switch (preset.platform) {
    case "Linux":
    case "Linux/X11": {
      const arch = str(option("binary_format/architecture"), "x86_64") || "x86_64";
      return { files: [`linux_${mode}.${arch}`] };
    }
    case "Windows Desktop": {
      const arch = str(option("binary_format/architecture"), "x86_64") || "x86_64";
      return { files: [`windows_${mode}_${arch}.exe`] };
    }
    case "macOS":
      return { files: ["macos.zip"] };
    case "iOS":
      return { files: ["ios.zip"] };
    case "visionOS":
      return { files: ["visionos.zip"] };
    case "Web": {
      const threads = option("variant/thread_support") === true ? "" : "nothreads_";
      const dlink = option("variant/extensions_support") === true ? "dlink_" : "";
      return { files: [`web_${dlink}${threads}${mode}.zip`] };
    }
    case "Android":
      if (option("gradle_build/use_gradle_build") === true) return { files: ["android_source.zip"] };
      return { files: [`android_${mode}.apk`] };
    default:
      return null;
  }
}

/** Missing template files of a preset for a mode, given the templates folder. */
export function missingTemplates(preset: ExportPreset, mode: ExportMode, dir: string, projectDir: string): { missing: string[]; known: boolean } {
  const need = requiredTemplates(preset, mode);
  if (!need) return { missing: [], known: false };
  if (need.custom) {
    const custom = path.resolve(projectDir, need.custom.replace(/^res:\/\//, ""));
    return { missing: fs.existsSync(custom) ? [] : [custom], known: true };
  }
  return { missing: need.files.map((f) => path.join(dir, f)).filter((f) => !fs.existsSync(f)), known: true };
}

/** Options of a preset with credentials masked: secret-looking keys become {set}. */
export function maskedOptions(preset: ExportPreset, credentials: Credentials): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  const fromCredentials = credentials.byIndex.get(preset.index)?.options ?? new Map<string, boolean>();
  for (const [key, value] of preset.options) {
    if (fromCredentials.has(key)) continue;
    out[key] = isSecretOption(key) ? { set: !(value === "" || value === null) } : jsonValue(value);
  }
  for (const [key, set] of fromCredentials) out[key] = { set };
  return out;
}

/** Keys of [preset.N] with credentials masked. */
export function maskedPresetValues(preset: ExportPreset, credentials: Credentials): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  const fromCredentials = credentials.byIndex.get(preset.index)?.preset ?? new Map<string, boolean>();
  for (const [key, value] of preset.values) {
    if (fromCredentials.has(key)) continue;
    out[key] = isSecretOption(key) ? { set: !(value === "" || value === null) } : jsonValue(value);
  }
  for (const [key, set] of fromCredentials) out[key] = { set };
  return out;
}

/** Non-finite numbers become null, as in the value encoding. */
export function jsonValue(value: ConfigValue): unknown {
  if (typeof value === "number") return Number.isFinite(value) ? value : null;
  if (Array.isArray(value)) return value.map(jsonValue);
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(value)) out[k] = jsonValue(v);
    return out;
  }
  return value;
}
