import fs from "node:fs";
import path from "node:path";
import { GodotError } from "./errors.js";

export const PROJECT_FILE = "project.godot";
export const ENDPOINT_RELATIVE_PATH = path.join(".godot", "mcp_max", "endpoint.json");

/** Contents of <project>/.godot/mcp_max/endpoint.json, written by the plugin. */
export interface Endpoint {
  port: number;
  pid: number;
  token: string;
  project_path: string;
  godot_version: string;
  plugin_version: string;
  protocol: number;
  /** OS.get_executable_path() of the editor (plugins from M8 on). */
  executable?: string;
}

export interface FindProjectOptions {
  /** Value of --project. */
  projectArg?: string | undefined;
  env?: NodeJS.ProcessEnv;
  cwd: string;
}

function isFile(p: string): boolean {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
}

function isDirectory(p: string): boolean {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
}

/**
 * Turns a user-supplied path (a project folder or its project.godot) into the
 * absolute project folder. Throws project_not_found if it is neither.
 */
function resolveExplicit(input: string, cwd: string, source: string): string {
  const resolved = path.resolve(cwd, input);
  if (path.basename(resolved) === PROJECT_FILE && isFile(resolved)) {
    return path.dirname(resolved);
  }
  if (isDirectory(resolved) && isFile(path.join(resolved, PROJECT_FILE))) {
    return resolved;
  }
  throw new GodotError(
    "project_not_found",
    `${source} points to ${resolved}, which is not a Godot project (no ${PROJECT_FILE} there).`,
    `Pass the folder that contains ${PROJECT_FILE}, or the path to ${PROJECT_FILE} itself.`,
  );
}

/**
 * Finds the Godot project folder. Order: --project, env GODOT_PROJECT, then
 * the working directory and its parents up to the first one that contains
 * project.godot. An explicit value that is not a project is an error; it does
 * not fall through to the next source.
 */
export function findProject(options: FindProjectOptions): string {
  const env = options.env ?? process.env;
  if (options.projectArg !== undefined && options.projectArg !== "") {
    return resolveExplicit(options.projectArg, options.cwd, "--project");
  }
  const fromEnv = env.GODOT_PROJECT;
  if (fromEnv !== undefined && fromEnv !== "") {
    return resolveExplicit(fromEnv, options.cwd, "GODOT_PROJECT");
  }
  let dir = path.resolve(options.cwd);
  for (;;) {
    if (isFile(path.join(dir, PROJECT_FILE))) return dir;
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  throw new GodotError(
    "project_not_found",
    `No Godot project found: no --project, no GODOT_PROJECT, and no ${PROJECT_FILE} in ${path.resolve(options.cwd)} or any folder above it.`,
    "Start the server with --project <folder>, set GODOT_PROJECT, or run it from inside the project folder.",
  );
}

export function endpointPath(projectDir: string): string {
  return path.join(projectDir, ENDPOINT_RELATIVE_PATH);
}

/** Reads and validates the endpoint file. Always reads from disk. */
export function readEndpoint(projectDir: string): Endpoint {
  const file = endpointPath(projectDir);
  let text: string;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") {
      throw new GodotError(
        "endpoint_missing",
        `The endpoint file ${file} does not exist: the Godot editor is not open on this project, or the godot_mcp_max plugin is not enabled.`,
        "Open the project in the Godot editor and enable the plugin under Project > Project Settings > Plugins, then call wait_for_editor.",
      );
    }
    throw new GodotError("endpoint_invalid", `Cannot read ${file}: ${(err as Error).message}`);
  }
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch (err) {
    throw new GodotError(
      "endpoint_invalid",
      `The endpoint file ${file} is not valid JSON: ${(err as Error).message}`,
      "Restart the editor so the plugin writes a fresh endpoint file.",
    );
  }
  const e = value as Partial<Endpoint> | null;
  const problems: string[] = [];
  if (e === null || typeof e !== "object") problems.push("not an object");
  else {
    if (!Number.isInteger(e.port) || (e.port as number) < 1 || (e.port as number) > 65535) problems.push("port");
    if (typeof e.token !== "string" || e.token.length === 0) problems.push("token");
    if (typeof e.protocol !== "number") problems.push("protocol");
  }
  if (problems.length > 0) {
    throw new GodotError(
      "endpoint_invalid",
      `The endpoint file ${file} is missing or has invalid fields: ${problems.join(", ")}.`,
      "Restart the editor so the plugin writes a fresh endpoint file.",
    );
  }
  return value as Endpoint;
}
