import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { GodotError } from "../bridge/errors.js";

/**
 * Finding the Godot executable without an editor. Order:
 *   1. argument          the server's --godot <path>
 *   2. environment       GODOT_BIN, then GODOT
 *   3. editor            OS.get_executable_path() of the connected editor
 *   4. endpoint          the "executable" field of .godot/mcp_max/endpoint.json
 *   5. path              godot, godot4 or Godot on PATH
 *   6. default_location  the usual install places of the platform
 * An explicit value (1, 2) that is not a Godot executable is an error; it
 * does not fall through. Every candidate must answer --version.
 */

export type ExecutableSource = "argument" | "environment" | "editor" | "endpoint" | "path" | "default_location";

export interface Candidate {
  path: string;
  source: ExecutableSource;
  /** The environment variable, for source "environment". */
  variable?: string;
}

export interface VersionParts {
  major: number;
  minor: number;
  patch: number;
  status: string;
  build: string;
  hash: string;
  dotnet: boolean;
}

export interface GodotExecutable {
  path: string;
  /** "4.7.2-stable", the form the editor reports. */
  version: string;
  /** What --version printed: "4.7.2.stable.official.ed1daf0bf". */
  version_full: string;
  version_parts: VersionParts;
  source: ExecutableSource;
  variable?: string;
  dotnet: boolean;
}

export interface SearchInputs {
  godotArg?: string | undefined;
  editorExecutable?: string | undefined;
  endpointExecutable?: string | undefined;
}

export interface SearchDeps {
  env: NodeJS.ProcessEnv;
  platform: NodeJS.Platform;
  /** Whether p is a file this user may run. */
  isExecutable(p: string): boolean;
  /** Entries of a folder, [] when it does not exist. */
  listDir(p: string): string[];
  /** What `<p> --version` prints (first line), or null when it fails. */
  probeVersion(p: string): Promise<string | null>;
  /** The path with links resolved and its real case, to drop duplicates. */
  canonical(p: string): string;
}

export function realDeps(env: NodeJS.ProcessEnv): SearchDeps {
  return {
    env,
    platform: process.platform,
    isExecutable(p) {
      try {
        const stat = fs.statSync(p);
        if (!stat.isFile()) return false;
        if (process.platform === "win32") return true;
        fs.accessSync(p, fs.constants.X_OK);
        return true;
      } catch {
        return false;
      }
    },
    listDir(p) {
      try {
        return fs.readdirSync(p);
      } catch {
        return [];
      }
    },
    canonical(p) {
      try {
        return fs.realpathSync.native(p);
      } catch {
        return p;
      }
    },
    probeVersion(p) {
      return new Promise((resolve) => {
        execFile(p, ["--version"], { env, timeout: 15_000, windowsHide: true }, (error, stdout) => {
          const line = String(stdout ?? "")
            .split("\n")
            .map((l) => l.trim())
            .find((l) => /^\d+\.\d+/.test(l));
          resolve(error || !line ? null : line);
        });
      });
    },
  };
}

function homeOf(env: NodeJS.ProcessEnv, platform: NodeJS.Platform): string {
  if (platform === "win32") return env.USERPROFILE ?? env.HOME ?? os.homedir();
  return env.HOME ?? os.homedir();
}

/** PATH names tried in each folder. */
function pathNames(platform: NodeJS.Platform): string[] {
  if (platform === "win32") return ["godot.exe", "godot4.exe", "Godot.exe", "godot.cmd", "godot4.cmd"];
  return ["godot", "godot4", "Godot"];
}

/** The usual install places, in the order they are tried. */
export function defaultLocations(deps: SearchDeps): string[] {
  const { env, platform } = deps;
  const home = homeOf(env, platform);
  const join = platform === "win32" ? path.win32.join : path.posix.join;
  const out: string[] = [];
  if (platform === "darwin") {
    for (const apps of ["/Applications", join(home, "Applications")]) {
      const bundles = deps
        .listDir(apps)
        .filter((name) => /^godot.*\.app$/i.test(name))
        .sort((a, b) => (a === "Godot.app" ? -1 : b === "Godot.app" ? 1 : a.localeCompare(b)));
      for (const bundle of bundles) out.push(join(apps, bundle, "Contents", "MacOS", "Godot"));
    }
    out.push(join(home, "Library", "Application Support", "Steam", "steamapps", "common", "Godot Engine", "Godot.app", "Contents", "MacOS", "Godot"));
  } else if (platform === "win32") {
    const roots = [env.ProgramFiles, env["ProgramFiles(x86)"], env.LOCALAPPDATA ? join(env.LOCALAPPDATA, "Programs") : undefined];
    for (const root of roots) {
      if (!root) continue;
      const dir = join(root, "Godot");
      for (const name of deps.listDir(dir).filter((n) => /^godot.*\.exe$/i.test(n) && !/console/i.test(n)).sort()) {
        out.push(join(dir, name));
      }
    }
    if (env.LOCALAPPDATA) out.push(join(env.LOCALAPPDATA, "Microsoft", "WinGet", "Links", "godot.exe"));
    out.push(join(home, "scoop", "shims", "godot.exe"));
  } else {
    out.push(
      "/usr/local/bin/godot",
      "/usr/bin/godot",
      join(home, ".local", "bin", "godot"),
      "/var/lib/flatpak/exports/bin/org.godotengine.Godot",
      join(home, ".local", "share", "flatpak", "exports", "bin", "org.godotengine.Godot"),
      "/snap/bin/godot-4",
    );
  }
  return out;
}

/** Every candidate in search order, without duplicates. */
export function candidates(inputs: SearchInputs, deps: SearchDeps): Candidate[] {
  const out: Candidate[] = [];
  const seen = new Set<string>();
  const add = (candidate: Candidate): void => {
    const key = deps.isExecutable(candidate.path) ? deps.canonical(candidate.path) : candidate.path;
    if (seen.has(key)) return;
    seen.add(key);
    out.push(candidate);
  };
  if (inputs.godotArg) add({ path: inputs.godotArg, source: "argument" });
  for (const variable of ["GODOT_BIN", "GODOT"]) {
    const value = deps.env[variable];
    if (value) add({ path: value, source: "environment", variable });
  }
  if (inputs.editorExecutable) add({ path: inputs.editorExecutable, source: "editor" });
  if (inputs.endpointExecutable) add({ path: inputs.endpointExecutable, source: "endpoint" });
  const sep = deps.platform === "win32" ? ";" : ":";
  const join = deps.platform === "win32" ? path.win32.join : path.posix.join;
  for (const dir of (deps.env.PATH ?? deps.env.Path ?? "").split(sep).filter((d) => d.length > 0)) {
    for (const name of pathNames(deps.platform)) {
      const full = join(dir, name);
      if (deps.isExecutable(full)) add({ path: full, source: "path" });
    }
  }
  for (const location of defaultLocations(deps)) {
    if (deps.isExecutable(location)) add({ path: location, source: "default_location" });
  }
  return out;
}

/** Splits "4.7.2.stable.official.ed1daf0bf" or "4.5.stable.mono.official.abc". */
export function parseVersion(full: string): VersionParts | null {
  const parts = full.trim().split(".");
  const numbers: number[] = [];
  let i = 0;
  while (i < parts.length && /^\d+$/.test(parts[i] as string) && numbers.length < 3) {
    numbers.push(Number(parts[i]));
    i++;
  }
  if (numbers.length < 2) return null;
  const status = parts[i] ?? "";
  i++;
  let dotnet = false;
  if (parts[i] === "mono") {
    dotnet = true;
    i++;
  }
  const build = parts[i] ?? "";
  const hash = parts.slice(i + 1).join(".");
  return { major: numbers[0] as number, minor: numbers[1] as number, patch: numbers[2] ?? 0, status, build, hash, dotnet };
}

/** "4.7.2-stable" (patch 0 is left out, as the engine does). */
export function shortVersion(parts: VersionParts): string {
  const numbers = parts.patch > 0 ? `${parts.major}.${parts.minor}.${parts.patch}` : `${parts.major}.${parts.minor}`;
  return `${numbers}-${parts.status}`;
}

/** The export templates folder name of a version: "4.7.2.stable", "4.5.stable.mono". */
export function templatesVersionName(parts: VersionParts): string {
  const numbers = parts.patch > 0 ? `${parts.major}.${parts.minor}.${parts.patch}` : `${parts.major}.${parts.minor}`;
  return `${numbers}.${parts.status}${parts.dotnet ? ".mono" : ""}`;
}

export interface SearchResult {
  found: GodotExecutable | null;
  candidates: Array<Candidate & { version?: string; problem?: string }>;
  searched: string[];
}

function describeSearch(deps: SearchDeps, inputs: SearchInputs): string[] {
  const out: string[] = [];
  out.push(inputs.godotArg ? `--godot ${inputs.godotArg}` : "--godot (not given)");
  for (const variable of ["GODOT_BIN", "GODOT"]) out.push(deps.env[variable] ? `${variable}=${deps.env[variable]}` : `${variable} (not set)`);
  out.push(inputs.editorExecutable ? `connected editor: ${inputs.editorExecutable}` : "connected editor (none)");
  out.push(inputs.endpointExecutable ? `endpoint file: ${inputs.endpointExecutable}` : "endpoint file (none, or no executable in it)");
  out.push(`PATH: ${pathNames(deps.platform).join(", ")}`);
  out.push(...defaultLocations(deps).map((p) => `default location: ${p}`));
  return out;
}

/**
 * Searches in order and checks candidates with --version until one answers.
 * The remaining candidates are listed without being run.
 */
export async function findGodot(inputs: SearchInputs, deps: SearchDeps): Promise<SearchResult> {
  const list = candidates(inputs, deps);
  const checked: SearchResult["candidates"] = [];
  let found: GodotExecutable | null = null;
  for (const candidate of list) {
    if (found) {
      checked.push(candidate);
      continue;
    }
    const explicit = candidate.source === "argument" || candidate.source === "environment";
    if (!deps.isExecutable(candidate.path)) {
      const problem = "not an executable file";
      if (explicit) {
        const what = candidate.source === "argument" ? "--godot" : candidate.variable;
        throw new GodotError(
          "godot_not_found",
          `${what} names ${candidate.path}, which is ${problem}.`,
          `Point ${what} at the Godot executable (on macOS: Godot.app/Contents/MacOS/Godot), or remove it to let the server search.`,
          { searched: describeSearch(deps, inputs) },
        );
      }
      checked.push({ ...candidate, problem });
      continue;
    }
    const full = await deps.probeVersion(candidate.path);
    const parts = full ? parseVersion(full) : null;
    if (!full || !parts) {
      const problem = "did not print a Godot version for --version";
      if (explicit) {
        const what = candidate.source === "argument" ? "--godot" : candidate.variable;
        throw new GodotError(
          "godot_not_found",
          `${what} names ${candidate.path}, which ${problem}.`,
          `Point ${what} at the Godot 4 executable.`,
          { searched: describeSearch(deps, inputs) },
        );
      }
      checked.push({ ...candidate, problem });
      continue;
    }
    found = {
      path: candidate.path,
      version: shortVersion(parts),
      version_full: full,
      version_parts: parts,
      source: candidate.source,
      dotnet: parts.dotnet,
      ...(candidate.variable ? { variable: candidate.variable } : {}),
    };
  }
  return { found, candidates: checked, searched: describeSearch(deps, inputs) };
}

/** The error for a search that found nothing. */
export function notFoundError(result: SearchResult): GodotError {
  return new GodotError(
    "godot_not_found",
    "No Godot executable found. Searched, in order: " + result.searched.join("; ") + ".",
    "Start the server with --godot <path to the Godot executable>, or set GODOT_BIN. With the editor open and connected, its executable is used.",
    { searched: result.searched, candidates: result.candidates },
  );
}

/**
 * Where export templates of this executable live: <exe dir>/editor_data in
 * self-contained mode (a ._sc_ or _sc_ file next to the executable), else
 * the editor's data folder of the platform.
 */
export function templatesDir(exe: GodotExecutable, deps: Pick<SearchDeps, "env" | "platform">, exists: (p: string) => boolean = fs.existsSync): string {
  const { env, platform } = deps;
  const name = templatesVersionName(exe.version_parts);
  const pathApi = platform === "win32" ? path.win32 : path.posix;
  const exeDir = pathApi.dirname(exe.path);
  if (exists(pathApi.join(exeDir, "._sc_")) || exists(pathApi.join(exeDir, "_sc_"))) {
    return pathApi.join(exeDir, "editor_data", "export_templates", name);
  }
  const home = homeOf(env, platform);
  if (platform === "darwin") return pathApi.join(home, "Library", "Application Support", "Godot", "export_templates", name);
  if (platform === "win32") return pathApi.join(env.APPDATA ?? pathApi.join(home, "AppData", "Roaming"), "Godot", "export_templates", name);
  return pathApi.join(env.XDG_DATA_HOME || pathApi.join(home, ".local", "share"), "godot", "export_templates", name);
}

/** Where the official templates of a version can be downloaded. */
export function templatesDownloadHint(exe: GodotExecutable): string {
  const v = exe.version_parts;
  const numbers = v.patch > 0 ? `${v.major}.${v.minor}.${v.patch}` : `${v.major}.${v.minor}`;
  return (
    `Install the export templates for Godot ${numbers}-${v.status}${v.dotnet ? " (.NET)" : ""}: in the editor, Editor > Manage Export Templates > Download and Install; ` +
    `or download the .tpz from https://godotengine.org/download/archive/${numbers}-${v.status}/ and unpack its templates folder into ${templatesVersionName(v)} under the export_templates folder.`
  );
}
