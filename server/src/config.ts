import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { DEFAULT_PROFILE, PROFILES, defaultToolsets, listWords, profileNames, resolveToolsets } from "./profiles.js";

export const SERVER_NAME = "godot-mcp-max";

/** The server package's root folder (holds package.json; dist/ and src/ sit inside it). */
export const PACKAGE_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

function readPackageVersion(): string {
  const raw = fs.readFileSync(path.join(PACKAGE_ROOT, "package.json"), "utf8");
  const version = (JSON.parse(raw) as { version?: unknown }).version;
  if (typeof version !== "string" || version === "") throw new Error("package.json has no version");
  return version;
}

/** The one version of the project: package.json's. plugin.cfg must match it (a test checks). */
export const SERVER_VERSION = readPackageVersion();
/** Wire protocol version spoken with the editor plugin. */
export const PROTOCOL_VERSION = 1;

export interface ServerConfig {
  /** Value of --project, if given. */
  projectArg?: string;
  /** Value of --godot (the Godot executable for headless runs and exports), if given. */
  godotArg?: string;
  /** Toolsets on at the start of a session; undefined means all. */
  toolsets?: string[];
  /** The profile named with --profile or GODOT_MCP_MAX_PROFILE, or the default one when no toolsets are listed either. */
  profile?: string;
  /** Register tools whose status is "wip" as well. */
  includeWip: boolean;
  /** Default per-request timeout for editor calls. */
  requestTimeoutMs: number;
  /** Working directory used for project discovery. */
  cwd: string;
  env: NodeJS.ProcessEnv;
}

export interface InstallArgs {
  project: string;
  force: boolean;
  enable: boolean;
}

export interface DoctorArgs {
  /** Folder of the project to check; defaults to discovery from the working directory. */
  project?: string;
  godot?: string;
}

export type ParsedArgs =
  | { kind: "run"; config: ServerConfig }
  | { kind: "install"; args: InstallArgs }
  | { kind: "doctor"; args: DoctorArgs }
  | { kind: "help" }
  | { kind: "version" };

export class ConfigError extends Error {
  override name = "ConfigError";
}

export const USAGE = `Usage:
  godot-mcp-max [options]                  Run the MCP server on stdio.
  godot-mcp-max install <project> [--force] [--no-enable]
                                           Copy the editor addon into a Godot
                                           project, enable it, and print the
                                           client configuration.
  godot-mcp-max doctor [--project <dir>] [--godot <path>]
                                           Check Node, Godot, the addon, the
                                           editor connection, export templates
                                           and GUT. Exit code 1 on a failure.
  godot-mcp-max --help | --version

MCP server (stdio) for a live Godot 4 editor running the godot_mcp_max addon.

Server options:
  --project <dir>     Godot project folder, or the path to its project.godot.
                      Default: env GODOT_PROJECT, then the first folder above
                      the working directory that contains project.godot.
  --godot <path>      Godot executable for headless runs and exports.
                      Default: env GODOT_BIN, then GODOT, then the connected
                      editor's executable, PATH and the usual install places.
  --profile <name>    The toolsets a session starts with: ${profileNames().join(", ")}.
                      Default: env GODOT_MCP_MAX_PROFILE, else ${DEFAULT_PROFILE}
                      (${listWords(defaultToolsets())});
                      full is every toolset.
  --toolsets <a,b>    Alone: only these toolsets. With --profile: these
                      toolsets in addition to the profile's.
                      Default: env GODOT_MCP_MAX_TOOLSETS.
  --help              Show this help.
  --version           Show the version.

Every session lists four tools whatever its toolsets: find_tools searches all
tools by what they do, list_toolsets and enable_toolsets show the toolsets and
turn them on and off, and call_tool calls any tool by name, turning its
toolset on first.

Install options:
  --force             Replace an addon of another version, and edit
                      project.godot while an editor has the project open.
  --no-enable         Copy the addon but leave project.godot unchanged.

Environment:
  GODOT_PROJECT                 Project folder (see --project).
  GODOT_BIN, GODOT              Godot executable (see --godot).
  GODOT_MCP_MAX_PROFILE         Profile (see --profile).
  GODOT_MCP_MAX_TOOLSETS        Comma-separated toolsets (see --toolsets).
  GODOT_MCP_MAX_INCLUDE_WIP=1   Also register tools that are still in progress.
  GODOT_MCP_MAX_TIMEOUT_MS      Default editor request timeout (30000).
`;

function splitList(value: string): string[] {
  return value
    .split(",")
    .map((s) => s.trim())
    .filter((s) => s.length > 0);
}

/** Parses command line arguments and environment into a configuration. */
export function parseArgs(
  argv: readonly string[],
  env: NodeJS.ProcessEnv = process.env,
  cwd: string = process.cwd(),
): ParsedArgs {
  if (argv[0] === "install") return { kind: "install", args: parseInstallArgs(argv.slice(1), cwd) };
  if (argv[0] === "doctor") return { kind: "doctor", args: parseDoctorArgs(argv.slice(1), cwd) };

  let projectArg: string | undefined;
  let toolsetsArg: string | undefined;
  let profileArg: string | undefined;
  let godotArg: string | undefined;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i] as string;
    const takeValue = (flag: string): string => {
      const eq = arg.indexOf("=");
      if (eq !== -1) return arg.slice(eq + 1);
      const next = argv[i + 1];
      if (next === undefined || next.startsWith("--")) {
        throw new ConfigError(`${flag} needs a value.`);
      }
      i++;
      return next;
    };
    if (arg === "--help" || arg === "-h") return { kind: "help" };
    if (arg === "--version" || arg === "-v") return { kind: "version" };
    if (arg === "--project" || arg.startsWith("--project=")) {
      projectArg = takeValue("--project");
    } else if (arg === "--godot" || arg.startsWith("--godot=")) {
      godotArg = takeValue("--godot");
    } else if (arg === "--toolsets" || arg.startsWith("--toolsets=")) {
      toolsetsArg = takeValue("--toolsets");
    } else if (arg === "--profile" || arg.startsWith("--profile=")) {
      profileArg = takeValue("--profile");
    } else {
      throw new ConfigError(`Unknown argument: ${arg}`);
    }
  }

  const toolsetsRaw = toolsetsArg ?? env.GODOT_MCP_MAX_TOOLSETS;
  const listed = toolsetsRaw !== undefined && toolsetsRaw.trim() !== "" ? splitList(toolsetsRaw) : undefined;
  const profileRaw = (profileArg ?? env.GODOT_MCP_MAX_PROFILE)?.trim();
  const named = profileRaw !== undefined && profileRaw !== "" ? profileRaw : undefined;
  // Neither a profile nor a toolset list: the default profile.
  const profile = named ?? (listed === undefined ? DEFAULT_PROFILE : undefined);
  if (profile !== undefined && !PROFILES[profile]) {
    throw new ConfigError(`Unknown profile "${profile}". Known profiles: ${profileNames().join(", ")}.`);
  }
  const toolsets = resolveToolsets(profile, listed);

  let requestTimeoutMs = 30_000;
  const timeoutRaw = env.GODOT_MCP_MAX_TIMEOUT_MS;
  if (timeoutRaw !== undefined && timeoutRaw !== "") {
    const parsed = Number(timeoutRaw);
    if (!Number.isFinite(parsed) || parsed <= 0) {
      throw new ConfigError(`GODOT_MCP_MAX_TIMEOUT_MS must be a positive number, got "${timeoutRaw}".`);
    }
    requestTimeoutMs = parsed;
  }

  const config: ServerConfig = {
    includeWip: env.GODOT_MCP_MAX_INCLUDE_WIP === "1",
    requestTimeoutMs,
    cwd: path.resolve(cwd),
    env,
  };
  if (projectArg !== undefined) config.projectArg = projectArg;
  if (godotArg !== undefined) config.godotArg = path.resolve(cwd, godotArg);
  if (toolsets !== undefined) config.toolsets = toolsets;
  if (profile !== undefined) config.profile = profile;
  return { kind: "run", config };
}

/** Reads "--flag value" and "--flag=value"; returns the value and the index of the last argument used. */
function flagValue(argv: readonly string[], i: number, flag: string): [string, number] {
  const arg = argv[i] as string;
  const eq = arg.indexOf("=");
  if (eq !== -1) return [arg.slice(eq + 1), i];
  const next = argv[i + 1];
  if (next === undefined || next.startsWith("--")) throw new ConfigError(`${flag} needs a value.`);
  return [next, i + 1];
}

function parseInstallArgs(argv: readonly string[], cwd: string): InstallArgs {
  let project: string | undefined;
  let force = false;
  let enable = true;
  for (const arg of argv) {
    if (arg === "--force") force = true;
    else if (arg === "--no-enable") enable = false;
    else if (arg.startsWith("--")) throw new ConfigError(`Unknown install option: ${arg}`);
    else if (project === undefined) project = arg;
    else throw new ConfigError(`install takes one project folder; got also "${arg}".`);
  }
  if (project === undefined) throw new ConfigError("install needs the project folder: godot-mcp-max install <project>");
  return { project: path.resolve(cwd, project), force, enable };
}

function parseDoctorArgs(argv: readonly string[], cwd: string): DoctorArgs {
  const out: DoctorArgs = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i] as string;
    if (arg === "--project" || arg.startsWith("--project=")) {
      const [value, last] = flagValue(argv, i, "--project");
      out.project = path.resolve(cwd, value);
      i = last;
    } else if (arg === "--godot" || arg.startsWith("--godot=")) {
      const [value, last] = flagValue(argv, i, "--godot");
      out.godot = path.resolve(cwd, value);
      i = last;
    } else {
      throw new ConfigError(`Unknown doctor option: ${arg}`);
    }
  }
  return out;
}
