import fs from "node:fs";
import path from "node:path";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { compareVersions } from "./manifest.js";
import {
  baseResult,
  cancelledError,
  changedFiles,
  editorMayBeOpen,
  projectDir,
  requireGodot,
  rescanEditor,
  runEnv,
  searchGodot,
  snapshot,
  toAbsolute,
  toResPath,
} from "../headless/context.js";
import { templatesDir, templatesDownloadHint, templatesVersionName, type GodotExecutable } from "../headless/executable.js";
import {
  findPreset,
  KNOWN_PLATFORMS,
  maskedOptions,
  maskedPresetValues,
  missingTemplates,
  readCredentials,
  readExportPresets,
  type ExportPreset,
} from "../headless/export-presets.js";
import { listPackFiles } from "../headless/pack-files.js";
import { runGodotProcess } from "../headless/process.js";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Export tools. list_export_presets and get_export_info read
 * export_presets.cfg (no editor, no export run); export_project and
 * export_patch_pck run `godot --headless --path <project> --export-*`, which
 * the plugin recognises and stays out of (no endpoint file is written).
 */

const EXPORT_TIMEOUT_MS = 600_000;

/** File extensions each platform's export path takes. */
const EXTENSIONS: Record<string, string[]> = {
  Linux: ["x86_64", "x86_32", "arm64", "arm32", "rv64", "ppc64", "ppc32", "loongarch64", ""],
  "Windows Desktop": ["exe"],
  macOS: ["zip", "app", "dmg"],
  Web: ["html"],
  Android: ["apk", "aab"],
  iOS: ["ipa", "xcodeproj"],
  visionOS: ["ipa", "xcodeproj"],
};

function templatesInstalled(dir: string): boolean {
  try {
    return fs.readdirSync(dir).length > 0;
  } catch {
    return false;
  }
}

function keystoreProblem(preset: ExportPreset, mode: "release" | "debug", project: string, credentialsSet: Map<string, boolean>): string | null {
  if (preset.platform !== "Android" || mode !== "release") return null;
  const keystore = preset.options.get("keystore/release");
  const set = credentialsSet.get("keystore/release") === true || (typeof keystore === "string" && keystore !== "");
  if (!set) return "No release keystore (keystore/release): Android release exports must be signed.";
  if (typeof keystore === "string" && keystore !== "") {
    const file = path.resolve(project, keystore.replace(/^res:\/\//, ""));
    if (!fs.existsSync(file)) return `The release keystore ${keystore} does not exist.`;
  }
  return null;
}

/** Problems of a preset for an export mode; templates checked when dir is known. */
function presetProblems(preset: ExportPreset, project: string, dir: string | null, credentialsSet: Map<string, boolean>): string[] {
  const out: string[] = [];
  if (!preset.platform) out.push("The preset has no platform.");
  else if (!KNOWN_PLATFORMS.includes(preset.platform)) out.push(`Platform ${preset.platform} is not one this server knows; templates are not checked.`);
  if (!preset.export_path) out.push("export_path is empty: pass path to export_project.");
  else {
    const ext = path.extname(preset.export_path).replace(/^\./, "").toLowerCase();
    const allowed = EXTENSIONS[preset.platform];
    if (allowed && !allowed.includes(ext)) out.push(`export_path ${preset.export_path} does not end with an extension ${preset.platform} takes (${allowed.filter((e) => e).map((e) => `.${e}`).join(", ")}).`);
  }
  if (dir !== null && KNOWN_PLATFORMS.includes(preset.platform)) {
    for (const mode of ["release", "debug"] as const) {
      const missing = missingTemplates(preset, mode, dir, project).missing;
      if (missing.length > 0) out.push(`Export templates for ${mode} are missing: ${missing.join(", ")}.`);
    }
  }
  const keystore = keystoreProblem(preset, "release", project, credentialsSet);
  if (keystore) out.push(keystore);
  return out;
}

async function optionalGodot(ctx: ToolContext): Promise<GodotExecutable | null> {
  try {
    return (await searchGodot(ctx)).found;
  } catch {
    return null;
  }
}

// --- list_export_presets --------------------------------------------------------------------

export const listExportPresets = defineTool({
  name: "list_export_presets",
  toolset: "export",
  status: "stable",
  title: "List export presets",
  description:
    "Lists the project's export presets from export_presets.cfg, with no editor and no export run. Result: " +
    "{presets: [{index, name, platform, runnable, export_path, export_filter, include_filter, exclude_filter, " +
    "custom_features, dedicated_server, templates_installed (null when no Godot executable is found), problems: " +
    "[empty or odd export_path, unknown platform, missing templates, missing Android keystore]}], total, " +
    "file_exists}. Credentials are never read into the result.",
  input: z.object({}),
  handler: async (_args, ctx) => {
    const project = projectDir(ctx);
    const file = readExportPresets(project);
    const exe = file.presets.length > 0 ? await optionalGodot(ctx) : null;
    const dir = exe ? templatesDir(exe, { env: ctx.config.env, platform: process.platform }) : null;
    const credentials = readCredentials(project);
    const presets = file.presets.map((preset) => {
      const fromCredentials = credentials.byIndex.get(preset.index)?.options ?? new Map<string, boolean>();
      let installed: boolean | null = null;
      if (dir !== null) {
        installed = KNOWN_PLATFORMS.includes(preset.platform)
          ? missingTemplates(preset, "release", dir, project).missing.length === 0 && missingTemplates(preset, "debug", dir, project).missing.length === 0
          : templatesInstalled(dir);
      }
      return {
        index: preset.index,
        name: preset.name,
        platform: preset.platform,
        runnable: preset.runnable,
        export_path: preset.export_path,
        export_filter: preset.export_filter,
        include_filter: preset.include_filter,
        exclude_filter: preset.exclude_filter,
        custom_features: preset.custom_features,
        dedicated_server: preset.dedicated_server,
        templates_installed: installed,
        problems: presetProblems(preset, project, dir, fromCredentials),
      };
    });
    return { presets, total: presets.length, file_exists: file.exists };
  },
});

// --- get_export_info ------------------------------------------------------------------------

const RESOURCE_EXTENSIONS = new Set([
  "tscn", "scn", "tres", "res", "gd", "gdshader", "gdshaderinc", "shader", "png", "jpg", "jpeg", "webp", "svg", "bmp", "tga", "exr", "hdr",
  "ktx", "dds", "wav", "ogg", "mp3", "glb", "gltf", "fbx", "obj", "blend", "dae", "ttf", "otf", "woff", "woff2", "fnt", "font", "json",
  "csv", "translation", "material", "mesh", "anim", "theme", "stylebox", "gdextension", "cs",
]);

/**
 * A preset filter as Godot applies it: String.matchn (no case, "*" matches
 * any characters including "/", "?" one character) against the whole path,
 * with and without "res://".
 */
function globToRegExp(glob: string): RegExp {
  const pattern = glob.trim().replace(/^res:\/\//, "");
  let re = "";
  for (const c of pattern) {
    if (c === "*") re += ".*";
    else if (c === "?") re += ".";
    else re += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
  }
  return new RegExp(`^${re}$`, "i");
}

function filterList(text: string): RegExp[] {
  return text
    .split(",")
    .map((s) => s.trim())
    .filter((s) => s.length > 0)
    .map(globToRegExp);
}

/** An estimate of what a preset exports: counts, bytes and extensions of the source files. */
function estimateFiles(project: string, preset: ExportPreset): Record<string, unknown> {
  const files: Array<{ rel: string; size: number }> = [];
  const walk = (dir: string, rel: string): void => {
    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    if (entries.some((e) => e.name === ".gdignore")) return;
    for (const entry of entries) {
      if (entry.name.startsWith(".")) continue;
      const full = path.join(dir, entry.name);
      const r = rel ? `${rel}/${entry.name}` : entry.name;
      if (entry.isDirectory()) walk(full, r);
      else if (entry.isFile() && !/\.(import|uid)$/.test(entry.name)) files.push({ rel: r, size: fs.statSync(full).size });
    }
  };
  walk(project, "");
  const include = filterList(preset.include_filter);
  const exclude = filterList(preset.exclude_filter);
  const listed = new Set(preset.export_files.map((f) => f.replace(/^res:\/\//, "")));
  const isResource = (rel: string): boolean => RESOURCE_EXTENSIONS.has(path.extname(rel).replace(/^\./, "").toLowerCase());
  const chosen = files.filter((f) => {
    let picked: boolean;
    switch (preset.export_filter) {
      case "resources":
      case "scenes":
        picked = listed.has(f.rel);
        break;
      case "exclude":
        picked = isResource(f.rel) && !listed.has(f.rel);
        break;
      default:
        picked = isResource(f.rel);
    }
    if (!picked && include.some((re) => re.test(f.rel))) picked = true;
    if (picked && exclude.some((re) => re.test(f.rel))) picked = false;
    return picked;
  });
  const byType: Record<string, { count: number; bytes: number }> = {};
  for (const f of chosen) {
    const ext = path.extname(f.rel).replace(/^\./, "").toLowerCase() || "(none)";
    byType[ext] = { count: (byType[ext]?.count ?? 0) + 1, bytes: (byType[ext]?.bytes ?? 0) + f.size };
  }
  const sorted: Record<string, { count: number; bytes: number }> = {};
  for (const key of Object.keys(byType).sort()) sorted[key] = byType[key] as { count: number; bytes: number };
  return {
    count: chosen.length,
    bytes: chosen.reduce((s, f) => s + f.size, 0),
    by_type: sorted,
    approximate: true,
    note:
      preset.export_filter === "resources" || preset.export_filter === "scenes"
        ? "Counts the listed files and include-filter matches only; their dependencies are exported too."
        : "Source files by extension; the export holds imported data instead of sources, so sizes differ.",
  };
}

export const getExportInfo = defineTool({
  name: "get_export_info",
  toolset: "export",
  status: "stable",
  title: "Get export info",
  description:
    "Says whether the project can be exported, with no editor and no export run. Result: {godot {path, version} | " +
    "null, templates {installed, path, version_needed}, presets (count), preset? (with preset: name or index): " +
    "{index, name, platform, values (every key of the preset), options (every platform option), files {count, " +
    "bytes, by_type, approximate} (an estimate of what it exports), ready, blockers [missing templates, empty " +
    "export_path, unknown platform, missing keystore, ...]}}. Credentials (passwords, keys, keystore users, the " +
    "script encryption key; the editor keeps them in .godot/export_credentials.cfg) are never returned: only " +
    "{set: true|false}.",
  input: z.object({
    preset: z.union([z.string().min(1), z.number().int().min(0)]).optional().describe("Preset name or index."),
  }),
  handler: async (args, ctx) => {
    const project = projectDir(ctx);
    const file = readExportPresets(project);
    const exe = await optionalGodot(ctx);
    const dir = exe ? templatesDir(exe, { env: ctx.config.env, platform: process.platform }) : null;
    const out: Record<string, unknown> = {
      godot: exe ? { path: exe.path, version: exe.version, dotnet: exe.dotnet } : null,
      templates: exe
        ? { installed: templatesInstalled(dir as string), path: dir, version_needed: templatesVersionName(exe.version_parts) }
        : { installed: null, path: null, version_needed: null },
      presets: file.presets.length,
      file_exists: file.exists,
    };
    if (args.preset === undefined) return out;
    const preset = findPreset(file, args.preset);
    const credentials = readCredentials(project);
    const fromCredentials = credentials.byIndex.get(preset.index)?.options ?? new Map<string, boolean>();
    const blockers = presetProblems(preset, project, dir, fromCredentials).filter((p) => !p.startsWith("Export templates for debug"));
    if (!exe) blockers.push("No Godot executable found: set --godot or GODOT_BIN.");
    out.preset = {
      index: preset.index,
      name: preset.name,
      platform: preset.platform,
      values: maskedPresetValues(preset, credentials),
      options: maskedOptions(preset, credentials),
      files: estimateFiles(project, preset),
      ready: blockers.length === 0,
      blockers,
    };
    return out;
  },
});

// --- export_project and export_patch_pck --------------------------------------------------------

const EXPORT_ERROR = /^(Project export for preset|Cannot export project|Save PCK|Save ZIP|Patch Creation|Export path|Invalid export preset|Failed to export|Cannot create file|Could not write)/i;

interface ExportRun {
  preset: ExportPreset;
  output: string;
  flag: "--export-release" | "--export-debug" | "--export-pack" | "--export-patch";
  extra: string[];
  timeoutMs: number;
}

/** Files in the output's folder written since the run started (the output included). */
function writtenBeside(output: string, since: number): string[] {
  const dir = path.dirname(output);
  try {
    return fs
      .readdirSync(dir)
      .map((name) => path.join(dir, name))
      .filter((file) => {
        try {
          const stat = fs.statSync(file);
          return stat.mtimeMs >= since - 1_000;
        } catch {
          return false;
        }
      })
      .sort();
  } catch {
    return [];
  }
}

async function runExport(ctx: ToolContext, exe: GodotExecutable, project: string, run: ExportRun): Promise<Record<string, unknown>> {
  fs.mkdirSync(path.dirname(run.output), { recursive: true });
  const godotArgs = ["--headless", "--path", project, run.flag, run.preset.name, run.output, ...run.extra];
  const watch = editorMayBeOpen(ctx);
  const before = watch ? snapshot(project) : null;
  const outcome = await runGodotProcess({
    executable: exe.path,
    args: godotArgs,
    cwd: project,
    env: runEnv(ctx),
    timeoutMs: run.timeoutMs,
    signal: ctx.signal,
  });
  if (outcome.cancelled) throw cancelledError();
  const changed = before ? changedFiles(project, before, snapshot(project)) : [];
  const result = baseResult(outcome, exe, godotArgs);
  let exists = false;
  let size = 0;
  let fresh = false;
  try {
    const stat = fs.statSync(run.output);
    exists = stat.isFile() || stat.isDirectory();
    size = stat.isFile() ? stat.size : 0;
    fresh = stat.mtimeMs >= outcome.startedAt - 1_000;
  } catch {
    exists = false;
  }
  const exportErrors = outcome.messages.filter((m) => m.severity === "error" && EXPORT_ERROR.test(m.message));
  const inside = toResPath(project, run.output) !== run.output;
  result.preset = run.preset.name;
  result.output = {
    ...(result.output as Record<string, unknown>),
    path: run.output,
    ...(inside ? { res_path: toResPath(project, run.output) } : {}),
    exists,
    size_bytes: size,
    files: writtenBeside(run.output, outcome.startedAt),
  };
  result.success = outcome.exitCode === 0 && !outcome.timedOut && exists && fresh && exportErrors.length === 0;
  if (!result.success && exists && !fresh) result.stale_output = "The output file is older than this run: the export did not write it.";
  if (changed.length > 0) result.files_changed = changed.slice(0, 200);
  result.editor = await rescanEditor(ctx, inside || changed.length > 0);
  return result;
}

function outputPath(project: string, preset: ExportPreset, given: string | undefined): string {
  const raw = given ?? preset.export_path;
  if (!raw) {
    throw new GodotError(
      "invalid_params",
      `Preset "${preset.name}" has no export_path.`,
      "Pass path (res:// or absolute), or set the preset's export path in the editor's Export dialog.",
    );
  }
  return toAbsolute(project, raw, "path");
}

function refuseExisting(output: string, overwrite: boolean | undefined): void {
  if (overwrite !== true && fs.existsSync(output)) {
    throw new GodotError("already_exists", `${output} already exists.`, "Pass overwrite: true to replace it, or choose another path.");
  }
}

const presetInput = z.union([z.string().min(1), z.number().int().min(0)]).describe("Preset name or index.");
const exportTimeout = z
  .number()
  .int()
  .min(1_000)
  .max(EXPORT_TIMEOUT_MS)
  .optional()
  .describe(`Wall-clock limit in milliseconds (default and most ${EXPORT_TIMEOUT_MS}).`);

const EXPORT_RESULT_DOC =
  "Result: exit_code, signal?, timed_out, duration_ms, command, output {stdout, stderr, truncated} merged with " +
  "{path, res_path?, exists, size_bytes, files: [everything written beside it]}, errors, warnings, godot, " +
  "preset, success (exit code 0, the output present and written by this run, no export error in the output: " +
  "Godot's exit code alone is not proof), files_changed?, editor {connected, rescanned} (an open editor is " +
  "asked to rescan when the output is inside the project).";

export const exportProject = defineTool({
  name: "export_project",
  toolset: "export",
  status: "stable",
  title: "Export the project",
  description:
    "Exports the project with a preset by running Godot headless (--export-release, --export-debug or " +
    "--export-pack), with no editor needed. mode: release (default) or debug build a game binary and need the " +
    "export templates of this Godot version; pack writes only the game data as .pck or .zip and needs no " +
    "templates. path: res:// or absolute (default the preset's export_path, relative to the project); its folder " +
    "is created. overwrite: false (default) refuses an existing output. Refused before starting: " +
    "templates_missing (with where to get them), already_exists, invalid_params. On a fresh checkout Godot " +
    "imports first by itself. " +
    EXPORT_RESULT_DOC +
    " Plus mode, files_in_pack? (pack mode).",
  input: z.object({
    preset: presetInput,
    path: z.string().min(1).optional().describe("Output file (res:// or absolute)."),
    mode: z.enum(["release", "debug", "pack"]).optional().describe("release (default), debug or pack."),
    timeout_ms: exportTimeout,
    overwrite: z.boolean().optional().describe("Replace an existing output (default false)."),
  }),
  handler: async (args, ctx) => {
    const project = projectDir(ctx);
    const preset = findPreset(readExportPresets(project), args.preset);
    const mode = args.mode ?? "release";
    const output = outputPath(project, preset, args.path);
    if (mode === "pack" && !/\.(pck|zip)$/i.test(output)) {
      throw new GodotError("invalid_params", `A pack export writes a .pck or a .zip; ${output} is neither.`, "Pass a path ending in .pck or .zip.");
    }
    refuseExisting(output, args.overwrite);
    const exe = await requireGodot(ctx);
    if (mode !== "pack") {
      const dir = templatesDir(exe, { env: ctx.config.env, platform: process.platform });
      const { missing, known } = missingTemplates(preset, mode, dir, project);
      if (known && missing.length > 0) {
        throw new GodotError(
          "templates_missing",
          `A ${mode} export of "${preset.name}" (${preset.platform}) needs export templates that are not installed: ${missing.join(", ")}.`,
          `${templatesDownloadHint(exe)} A pack export (mode "pack") needs no templates.`,
          { missing, templates_dir: dir, version_needed: templatesVersionName(exe.version_parts) },
        );
      }
    }
    const flag = mode === "release" ? "--export-release" : mode === "debug" ? "--export-debug" : "--export-pack";
    const result = await runExport(ctx, exe, project, { preset, output, flag, extra: [], timeoutMs: args.timeout_ms ?? EXPORT_TIMEOUT_MS });
    result.mode = mode;
    if (mode === "pack" && result.success === true) {
      try {
        result.files_in_pack = listPackFiles(output).files.length;
      } catch {
        // Not a pack this reader knows.
      }
    }
    return result;
  },
});

export const exportPatchPck = defineTool({
  name: "export_patch_pck",
  toolset: "export",
  status: "stable",
  title: "Export a patch PCK",
  description:
    "Exports a patch: a .pck with only the files that changed since the given base packs (Godot --export-patch " +
    "with --patches, Godot 4.4 or newer), with no editor needed and no export templates. base_packs: the earlier " +
    ".pck files (default the preset's patches list). overwrite: false (default) refuses an existing output. " +
    EXPORT_RESULT_DOC +
    " Plus base_packs, files_in_patch? (res:// paths inside the patch). Error unsupported_version below Godot 4.4.",
  input: z.object({
    preset: presetInput,
    path: z.string().min(1).describe("Output .pck (res:// or absolute)."),
    base_packs: z.array(z.string().min(1)).max(100).optional().describe("Earlier .pck files the patch is made against."),
    timeout_ms: exportTimeout,
    overwrite: z.boolean().optional().describe("Replace an existing output (default false)."),
  }),
  handler: async (args, ctx) => {
    const project = projectDir(ctx);
    const preset = findPreset(readExportPresets(project), args.preset);
    const output = toAbsolute(project, args.path, "path");
    if (!/\.pck$/i.test(output)) throw new GodotError("invalid_params", `A patch is a .pck; ${output} is not.`);
    const bases = (args.base_packs && args.base_packs.length > 0 ? args.base_packs : preset.patches).map((p) => toAbsolute(project, p, "base_packs"));
    if (bases.length === 0) {
      throw new GodotError("invalid_params", "No base packs: pass base_packs, or list patches in the preset.");
    }
    for (const base of bases) {
      if (base.includes(",")) throw new GodotError("invalid_params", `A base pack path cannot contain a comma: ${base}.`);
      if (!fs.existsSync(base)) throw new GodotError("not_found", `No base pack at ${base}.`);
    }
    refuseExisting(output, args.overwrite);
    const exe = await requireGodot(ctx);
    if (compareVersions(exe.version, "4.4") < 0) {
      throw new GodotError("unsupported_version", `export_patch_pck needs Godot 4.4 or newer; ${exe.path} is ${exe.version}.`, "Use Godot 4.4 or newer (--godot or GODOT_BIN).");
    }
    const result = await runExport(ctx, exe, project, {
      preset,
      output,
      flag: "--export-patch",
      extra: ["--patches", bases.join(",")],
      timeoutMs: args.timeout_ms ?? EXPORT_TIMEOUT_MS,
    });
    result.base_packs = bases;
    if (result.success === true) {
      try {
        result.files_in_patch = listPackFiles(output).files;
      } catch {
        // Not a pack this reader knows.
      }
    }
    return result;
  },
});

export const EXPORT_TOOLS = [listExportPresets, getExportInfo, exportProject, exportPatchPck];
