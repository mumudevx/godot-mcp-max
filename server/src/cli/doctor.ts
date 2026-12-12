import fs from "node:fs";
import path from "node:path";
import { EditorClient } from "../bridge/editor-client.js";
import { ENDPOINT_RELATIVE_PATH, findProject } from "../bridge/discovery.js";
import { GodotError } from "../bridge/errors.js";
import { ConfigError, parseArgs, SERVER_VERSION, type DoctorArgs } from "../config.js";
import { findGodot, realDeps, templatesDir, templatesDownloadHint, type GodotExecutable } from "../headless/executable.js";
import { compareVersions } from "../tools/manifest.js";
import { addonVersion, ADDON_NAME, pidAlive } from "./install.js";
import { bridgeAutoload, pluginEnabled } from "./project-file.js";

export type CheckStatus = "ok" | "warn" | "fail";

export interface Check {
  name: string;
  status: CheckStatus;
  message: string;
  /** What to do, for warn and fail. */
  fix?: string;
}

export const MIN_NODE = "22.0.0";
export const MIN_GODOT = "4.5";

export interface DoctorDeps {
  env: NodeJS.ProcessEnv;
  cwd: string;
  nodeVersion: string;
  /** How long to wait for the editor's handshake. */
  editorTimeoutMs: number;
}

function defaultDeps(): DoctorDeps {
  return { env: process.env, cwd: process.cwd(), nodeVersion: process.versions.node, editorTimeoutMs: 5_000 };
}

function check(name: string, status: CheckStatus, message: string, fix?: string): Check {
  return fix === undefined ? { name, status, message } : { name, status, message, fix };
}

async function godotChecks(args: DoctorArgs, project: string | null, deps: DoctorDeps): Promise<{ checks: Check[]; exe: GodotExecutable | null }> {
  let endpointExecutable: string | undefined;
  if (project) {
    try {
      const raw = JSON.parse(fs.readFileSync(path.join(project, ENDPOINT_RELATIVE_PATH), "utf8")) as { executable?: unknown };
      if (typeof raw.executable === "string" && raw.executable !== "") endpointExecutable = raw.executable;
    } catch {
      // No endpoint file.
    }
  }
  try {
    const result = await findGodot({ godotArg: args.godot, endpointExecutable }, realDeps(deps.env));
    const exe = result.found;
    if (!exe) {
      return {
        checks: [
          check(
            "godot",
            "fail",
            `No Godot executable found (searched: ${result.searched.join("; ")}).`,
            "Install Godot 4.5 or newer, or pass --godot <path> (on macOS Godot.app/Contents/MacOS/Godot), or set GODOT_BIN.",
          ),
        ],
        exe: null,
      };
    }
    const where = `${exe.path} (${exe.source}${exe.variable ? ` ${exe.variable}` : ""})`;
    if (compareVersions(exe.version, MIN_GODOT) < 0) {
      return {
        checks: [check("godot", "fail", `Godot ${exe.version} at ${where} is older than ${MIN_GODOT}.`, `Install Godot ${MIN_GODOT} or newer.`)],
        exe,
      };
    }
    return { checks: [check("godot", "ok", `Godot ${exe.version} at ${where}.`)], exe };
  } catch (err) {
    const e = err instanceof GodotError ? err : new GodotError("internal", String(err));
    return { checks: [check("godot", "fail", e.message, e.hint)], exe: null };
  }
}

async function editorCheck(project: string, deps: DoctorDeps): Promise<Check> {
  const file = path.join(project, ENDPOINT_RELATIVE_PATH);
  if (!fs.existsSync(file)) {
    return check(
      "editor",
      "warn",
      "No editor is running the plugin for this project (no endpoint file).",
      "Open the project in the Godot editor with the plugin enabled; the tools that need an editor wait for it.",
    );
  }
  let pid: unknown;
  try {
    pid = (JSON.parse(fs.readFileSync(file, "utf8")) as { pid?: unknown }).pid;
  } catch {
    return check("editor", "fail", `The endpoint file ${file} cannot be read.`, "Close the editor, delete the file and open the editor again.");
  }
  if (typeof pid === "number" && !pidAlive(pid)) {
    return check(
      "editor",
      "warn",
      `The endpoint file names editor pid ${pid}, which is not running (left by an editor that crashed).`,
      "Open the project in the editor again; the plugin writes a new endpoint file.",
    );
  }
  const client = new EditorClient({ locateProject: () => project, handshakeTimeoutMs: deps.editorTimeoutMs });
  try {
    const hello = await client.connect({ timeoutMs: deps.editorTimeoutMs });
    const versions = `Godot ${hello.godot_version}, plugin ${hello.plugin_version}${hello.headless ? ", headless" : ""}`;
    if (hello.plugin_version !== SERVER_VERSION) {
      return check(
        "editor",
        "fail",
        `The editor answers (${versions}) but its plugin is not the server's version ${SERVER_VERSION}.`,
        "Run godot-mcp-max install <project> --force, then reload the plugin or restart the editor.",
      );
    }
    return check("editor", "ok", `The editor answers (${versions}, pid ${String(pid)}).`);
  } catch (err) {
    const e = err instanceof GodotError ? err : new GodotError("internal", String(err));
    return check("editor", "fail", `The editor did not answer: ${e.code}: ${e.message}`, e.hint ?? "Restart the editor.");
  } finally {
    client.close();
  }
}

function projectChecks(project: string): Check[] {
  const out: Check[] = [];
  const addonDir = path.join(project, "addons", ADDON_NAME);
  const installed = fs.existsSync(path.join(addonDir, "plugin.cfg")) ? addonVersion(addonDir) : null;
  const installHint = `Run godot-mcp-max install ${project}`;
  if (!fs.existsSync(addonDir)) {
    out.push(check("addon", "fail", `The addon is not in ${addonDir}.`, `${installHint}.`));
  } else if (installed === null) {
    out.push(check("addon", "fail", `${addonDir} has no readable plugin.cfg version.`, `${installHint} --force.`));
  } else if (installed !== SERVER_VERSION) {
    out.push(check("addon", "fail", `The addon is version ${installed}; the server is ${SERVER_VERSION}.`, `${installHint} --force.`));
  } else {
    out.push(check("addon", "ok", `Addon ${installed} in ${addonDir}, the same version as the server.`));
  }
  const text = fs.readFileSync(path.join(project, "project.godot"), "utf8");
  if (pluginEnabled(text)) {
    out.push(check("plugin", "ok", "The plugin is enabled in project.godot."));
  } else {
    out.push(
      check(
        "plugin",
        "fail",
        "The plugin is not enabled in project.godot.",
        `${installHint} (with the editor closed), or enable Godot MCP Max in Project > Project Settings > Plugins.`,
      ),
    );
  }
  const bridge = bridgeAutoload(text);
  if (bridge === null) {
    out.push(
      check(
        "bridge",
        "warn",
        "The game bridge autoload GodotMcpMaxBridge is not registered: the runtime, input and testing tools cannot reach a running game.",
        `${installHint}, or call the reload_plugin tool once with the editor open.`,
      ),
    );
  } else {
    out.push(check("bridge", "ok", `The game bridge autoload is registered (${bridge}).`));
  }
  const gutCfg = path.join(project, "addons", "gut", "plugin.cfg");
  if (fs.existsSync(path.join(project, "addons", "gut", "gut_cmdln.gd"))) {
    const gutVersion = addonVersion(path.dirname(gutCfg));
    out.push(check("gut", "ok", `GUT ${gutVersion ?? "(version unknown)"} is installed; run_gut_tests can run.`));
  } else {
    out.push(
      check(
        "gut",
        "warn",
        "GUT is not installed (optional; only run_gut_tests needs it).",
        "Install GUT into res://addons/gut from the Asset Library or https://github.com/bitwes/Gut/releases.",
      ),
    );
  }
  return out;
}

/** The server version and the toolsets a session starts with, from the environment (the client's arguments are not known here). */
function serverCheck(env: NodeJS.ProcessEnv, cwd: string): Check {
  try {
    const parsed = parseArgs([], env, cwd);
    if (parsed.kind !== "run") return check("server", "ok", `godot-mcp-max ${SERVER_VERSION}.`);
    const { profile, toolsets } = parsed.config;
    const start =
      profile === undefined
        ? `the toolsets ${(toolsets ?? []).join(", ")} (GODOT_MCP_MAX_TOOLSETS)`
        : env.GODOT_MCP_MAX_PROFILE?.trim()
          ? `the ${profile} profile (GODOT_MCP_MAX_PROFILE)`
          : `the ${profile} profile (the default; find_tools loads the other tools, --profile full lists them all)`;
    return check("server", "ok", `godot-mcp-max ${SERVER_VERSION}; sessions start with ${start}.`);
  } catch (err) {
    if (!(err instanceof ConfigError)) throw err;
    return check("server", "fail", `godot-mcp-max ${SERVER_VERSION} would not start: ${err.message}`, "Fix GODOT_MCP_MAX_PROFILE, GODOT_MCP_MAX_TOOLSETS or GODOT_MCP_MAX_TIMEOUT_MS.");
  }
}

/** Runs every check. The exit code is 1 when any check fails. */
export async function runDoctor(args: DoctorArgs, overrides: Partial<DoctorDeps> = {}): Promise<{ checks: Check[]; exitCode: number }> {
  const deps = { ...defaultDeps(), ...overrides };
  const checks: Check[] = [];
  if (compareVersions(deps.nodeVersion, MIN_NODE) < 0) {
    checks.push(check("node", "fail", `Node.js ${deps.nodeVersion} is older than ${MIN_NODE}.`, "Install Node.js 22 or newer."));
  } else {
    checks.push(check("node", "ok", `Node.js ${deps.nodeVersion}.`));
  }
  checks.push(serverCheck(deps.env, deps.cwd));

  let project: string | null = null;
  try {
    project = findProject({ projectArg: args.project, env: deps.env, cwd: deps.cwd });
    checks.push(check("project", "ok", `Project ${project}.`));
  } catch (err) {
    const e = err instanceof GodotError ? err : new GodotError("internal", String(err));
    if (args.project !== undefined || deps.env.GODOT_PROJECT) checks.push(check("project", "fail", e.message, e.hint));
    else {
      checks.push(
        check(
          "project",
          "warn",
          "No Godot project found from the working directory; the project checks are skipped.",
          "Pass --project <folder>, or run doctor inside the project.",
        ),
      );
    }
  }

  const godot = await godotChecks(args, project, deps);
  checks.push(...godot.checks);
  if (godot.exe) {
    const dir = templatesDir(godot.exe, { env: deps.env, platform: process.platform });
    if (fs.existsSync(dir) && fs.readdirSync(dir).length > 0) {
      checks.push(check("templates", "ok", `Export templates in ${dir}.`));
    } else {
      checks.push(
        check("templates", "warn", `No export templates in ${dir} (only export_project and export_patch_pck need them).`, templatesDownloadHint(godot.exe)),
      );
    }
  }
  if (project) {
    checks.push(...projectChecks(project));
    checks.push(await editorCheck(project, deps));
  }
  return { checks, exitCode: checks.some((c) => c.status === "fail") ? 1 : 0 };
}

/** One line per check: "ok    name  message", with the fix indented below. */
export function formatChecks(checks: Check[]): string {
  const out: string[] = [];
  for (const c of checks) {
    out.push(`${c.status.padEnd(4)}  ${c.name.padEnd(9)} ${c.message}`);
    if (c.fix && c.status !== "ok") out.push(`${" ".repeat(16)}-> ${c.fix}`);
  }
  return out.join("\n") + "\n";
}
