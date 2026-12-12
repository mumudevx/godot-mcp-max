import path from "node:path";

export const SERVER_NAME = "godot-mcp-max";
export const SERVER_VERSION = "0.1.0";
/** Wire protocol version spoken with the editor plugin. */
export const PROTOCOL_VERSION = 1;

export interface ServerConfig {
  /** Value of --project, if given. */
  projectArg?: string;
  /** Value of --godot (the Godot executable for headless runs and exports), if given. */
  godotArg?: string;
  /** Toolsets to register; undefined means all. */
  toolsets?: string[];
  /** Register tools whose status is "wip" as well. */
  includeWip: boolean;
  /** Default per-request timeout for editor calls. */
  requestTimeoutMs: number;
  /** Working directory used for project discovery. */
  cwd: string;
  env: NodeJS.ProcessEnv;
}

export type ParsedArgs =
  | { kind: "run"; config: ServerConfig }
  | { kind: "help" }
  | { kind: "version" };

export class ConfigError extends Error {
  override name = "ConfigError";
}

export const USAGE = `Usage: godot-mcp-max [options]

MCP server (stdio) for a live Godot 4 editor running the godot_mcp_max addon.

Options:
  --project <dir>     Godot project folder, or the path to its project.godot.
                      Default: env GODOT_PROJECT, then the first folder above
                      the working directory that contains project.godot.
  --godot <path>      Godot executable for headless runs and exports.
                      Default: env GODOT_BIN, then GODOT, then the connected
                      editor's executable, PATH and the usual install places.
  --toolsets <a,b>    Only register tools from these toolsets.
                      Default: env GODOT_MCP_MAX_TOOLSETS, else all toolsets.
  --help              Show this help.
  --version           Show the version.

Environment:
  GODOT_PROJECT                 Project folder (see --project).
  GODOT_BIN, GODOT              Godot executable (see --godot).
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
  let projectArg: string | undefined;
  let toolsetsArg: string | undefined;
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
    } else {
      throw new ConfigError(`Unknown argument: ${arg}`);
    }
  }

  const toolsetsRaw = toolsetsArg ?? env.GODOT_MCP_MAX_TOOLSETS;
  const toolsets = toolsetsRaw !== undefined && toolsetsRaw.trim() !== "" ? splitList(toolsetsRaw) : undefined;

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
  return { kind: "run", config };
}
