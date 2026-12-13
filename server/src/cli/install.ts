import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { ENDPOINT_RELATIVE_PATH, PROJECT_FILE } from "../bridge/discovery.js";
import { PACKAGE_ROOT, SERVER_NAME, SERVER_VERSION, type InstallArgs } from "../config.js";
import { DEFAULT_PROFILE, defaultToolsets, listWords, profileNames } from "../profiles.js";
import { enablePlugin, ProjectFileError } from "./project-file.js";

export const ADDON_NAME = "godot_mcp_max";

/**
 * The addon folder to copy. In a repository checkout it is the repository's
 * own addons/godot_mcp_max (next to server/); in an installed package it is
 * the copy the build put into the package folder.
 */
export function addonSource(packageRoot: string = PACKAGE_ROOT): string {
  const inRepo = path.join(packageRoot, "..", "addons", ADDON_NAME);
  if (fs.existsSync(path.join(packageRoot, "..", "server", "package.json")) && fs.existsSync(path.join(inRepo, "plugin.cfg"))) {
    return path.resolve(inRepo);
  }
  const packaged = path.join(packageRoot, "addons", ADDON_NAME);
  if (fs.existsSync(path.join(packaged, "plugin.cfg"))) return packaged;
  throw new InstallError(`The addon is missing from this package (looked in ${packaged} and ${inRepo}).`);
}

/** The version field of an addon's plugin.cfg, or null when there is none. */
export function addonVersion(addonDir: string): string | null {
  let text: string;
  try {
    text = fs.readFileSync(path.join(addonDir, "plugin.cfg"), "utf8");
  } catch {
    return null;
  }
  const m = /^version\s*=\s*"([^"]*)"\s*$/m.exec(text);
  return m ? (m[1] as string) : null;
}

export class InstallError extends Error {
  override name = "InstallError";
}

/** Whether a process with this pid exists (signal 0). */
export function pidAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === "EPERM";
  }
}

function sameDir(a: string, b: string): boolean {
  try {
    return fs.realpathSync(a) === fs.realpathSync(b);
  } catch {
    return path.resolve(a) === path.resolve(b);
  }
}

/**
 * Editors that have the project open: the pid in the plugin's endpoint file
 * when it is alive, and processes whose command line opens the project in the
 * editor ("--path <project>" with "-e"/"--editor", or "<project>/project.godot").
 * Not found: an editor started from inside the folder with no path argument
 * and without the plugin. Processes are only listed, never signalled.
 */
export function editorsOnProject(projectDir: string, listing?: string): number[] {
  const found = new Set<number>();
  try {
    const endpoint = JSON.parse(fs.readFileSync(path.join(projectDir, ENDPOINT_RELATIVE_PATH), "utf8")) as { pid?: unknown };
    if (typeof endpoint.pid === "number" && pidAlive(endpoint.pid)) found.add(endpoint.pid);
  } catch {
    // No endpoint file.
  }
  let ps = listing;
  if (ps === undefined && process.platform !== "win32") {
    try {
      ps = execFileSync("ps", ["-axww", "-o", "pid=,command="], { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
    } catch {
      ps = "";
    }
  }
  for (const line of (ps ?? "").split("\n")) {
    const m = /^\s*(\d+)\s+(.*)$/.exec(line);
    if (!m) continue;
    const pid = Number(m[1]);
    if (pid === process.pid) continue;
    const words = (m[2] as string).split(/\s+/);
    const isEditor = words.includes("-e") || words.includes("--editor");
    let opens = false;
    for (let i = 0; i < words.length; i++) {
      const w = words[i] as string;
      if (w === "--path" && words[i + 1] !== undefined && sameDir(words[i + 1] as string, projectDir)) opens = isEditor;
      if (w.startsWith("--path=") && sameDir(w.slice(7), projectDir)) opens = isEditor;
      if (w.endsWith(PROJECT_FILE) && sameDir(path.dirname(w), projectDir)) opens = true;
    }
    if (opens) found.add(pid);
  }
  return [...found].sort((a, b) => a - b);
}

export interface InstallReport {
  project: string;
  addon_dir: string;
  version: string;
  /** "copied", "replaced" (another version or --force) or "kept" (same version already there). */
  addon: "copied" | "replaced" | "kept";
  previous_version: string | null;
  /** Edits made to project.godot; empty when nothing was needed or --no-enable. */
  project_changes: string[];
  enabled: boolean;
  /** Lines to show the user. */
  lines: string[];
}

function copyAddon(from: string, to: string): void {
  fs.cpSync(from, to, {
    recursive: true,
    filter: (src) => {
      const base = path.basename(src);
      return base !== ".DS_Store" && base !== ".godot";
    },
  });
}

/** The command that starts this server, for the client configuration. */
/**
 * Where a release's package is downloaded from: the tarball attached to the
 * GitHub release of that version. `npx -y <this URL>` runs the server.
 */
export function releasePackageUrl(version: string = SERVER_VERSION): string {
  return `https://github.com/mumudevx/${SERVER_NAME}/releases/download/v${version}/${SERVER_NAME}-${version}.tgz`;
}

export function serverCommand(entry: string = process.argv[1] ?? path.join(PACKAGE_ROOT, "dist", "index.js")): {
  command: string;
  args: string[];
} {
  let script = entry;
  try {
    script = fs.realpathSync(entry);
  } catch {
    // Keep it as given.
  }
  if (script.split(path.sep).includes("_npx")) return { command: "npx", args: ["-y", releasePackageUrl()] };
  return { command: "node", args: [script] };
}

function quote(arg: string): string {
  return /^[\w@%+=:,./-]+$/.test(arg) ? arg : `'${arg.replace(/'/g, "'\\''")}'`;
}

/** The text to paste into an MCP client's configuration: a JSON block and the plain command line. */
export function clientConfiguration(project: string, entry?: string): string[] {
  const { command, args } = serverCommand(entry);
  const all = [...args, "--project", project];
  const json = JSON.stringify({ mcpServers: { godot: { command, args: all } } }, null, 2);
  return [
    "MCP client configuration (stdio). As JSON, the form most clients accept:",
    "",
    ...json.split("\n"),
    "",
    "As a plain command line:",
    "",
    `  ${[command, ...all].map(quote).join(" ")}`,
    "",
    `Sessions start with the ${DEFAULT_PROFILE} profile (the ${listWords(defaultToolsets())} toolsets); find_tools finds`,
    `and loads the other tools when they are needed. To list more from the start, add "--profile" and one of`,
    `${listWords(profileNames().filter((n) => n !== DEFAULT_PROFILE), "or")} to the arguments (godot-mcp-max --help lists the options).`,
  ];
}

/**
 * Copies the addon into <project>/addons/godot_mcp_max and enables it in
 * project.godot. Touches nothing else in the project. Throws InstallError
 * with what to do when it refuses.
 */
export function install(args: InstallArgs, options: { source?: string; entry?: string; listing?: string } = {}): InstallReport {
  let project = args.project;
  if (path.basename(project) === PROJECT_FILE) project = path.dirname(project);
  const projectFile = path.join(project, PROJECT_FILE);
  if (!fs.existsSync(projectFile) || !fs.statSync(projectFile).isFile()) {
    throw new InstallError(`${project} is not a Godot project: there is no ${PROJECT_FILE} in it. Pass the folder that contains ${PROJECT_FILE}.`);
  }
  const source = options.source ?? addonSource();
  const version = addonVersion(source);
  if (version === null) throw new InstallError(`The addon at ${source} has no version in plugin.cfg.`);
  if (version !== SERVER_VERSION && options.source === undefined) {
    throw new InstallError(`The packaged addon is version ${version} but the server is ${SERVER_VERSION}; reinstall the package.`);
  }

  const target = path.join(project, "addons", ADDON_NAME);
  const exists = fs.existsSync(target);
  const previous = exists ? addonVersion(target) : null;
  if (exists && !args.force && previous !== version) {
    throw new InstallError(
      `${target} already holds ${previous === null ? "an addon without a readable version" : `version ${previous}`}, not ${version}. ` +
        "Run again with --force to replace it (the folder is removed and copied anew; nothing else changes).",
    );
  }

  // Check project.godot before copying anything, so a refusal changes nothing.
  const before = fs.readFileSync(projectFile, "utf8");
  let planned: ReturnType<typeof enablePlugin> | null = null;
  if (args.enable) {
    try {
      planned = enablePlugin(before);
    } catch (err) {
      if (err instanceof ProjectFileError) throw new InstallError(err.message);
      throw err;
    }
    if (planned.changes.length > 0 && !args.force) {
      const editors = editorsOnProject(project, options.listing);
      if (editors.length > 0) {
        throw new InstallError(
          `An editor has this project open (pid ${editors.join(", ")}). It rewrites project.godot when it saves, which would drop the change. ` +
            "Close the editor and run install again, or run it with --force and then enable the plugin in the open editor (Project > Project Settings > Plugins).",
        );
      }
    }
  }

  let addon: InstallReport["addon"] = "copied";
  if (exists && previous === version && !args.force) {
    addon = "kept";
  } else if (exists) {
    fs.rmSync(target, { recursive: true, force: true });
    copyAddon(source, target);
    addon = "replaced";
  } else {
    fs.mkdirSync(path.dirname(target), { recursive: true });
    copyAddon(source, target);
  }

  const changes = planned?.changes ?? [];
  if (planned && changes.length > 0) {
    // Written through a temp file and a rename, so a reader never sees half a file.
    const tmp = `${projectFile}.godot-mcp-max-tmp`;
    fs.writeFileSync(tmp, planned.text);
    fs.renameSync(tmp, projectFile);
  }

  const lines: string[] = [];
  if (addon === "kept") lines.push(`The addon ${version} is already in ${target}; left as it is.`);
  else if (addon === "replaced") lines.push(`Replaced the addon in ${target} (was ${previous ?? "unknown version"}) with ${version}.`);
  else lines.push(`Copied the addon ${version} to ${target}.`);
  if (!args.enable) {
    lines.push("project.godot was not changed (--no-enable). Enable the plugin in the editor: Project > Project Settings > Plugins > Godot MCP Max.");
  } else if (changes.length === 0) {
    lines.push("The plugin is already enabled in project.godot.");
  } else {
    lines.push("Enabled the plugin in project.godot:");
    for (const c of changes) lines.push(`  ${c}`);
  }
  lines.push("Open the project in the Godot editor (4.5 or newer); the Output panel shows \"[godot-mcp-max] Listening on ...\".", "");
  lines.push(...clientConfiguration(project, options.entry));
  return { project, addon_dir: target, version, addon, previous_version: previous, project_changes: changes, enabled: args.enable, lines };
}
