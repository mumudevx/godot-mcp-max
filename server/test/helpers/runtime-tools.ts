import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { expect } from "vitest";
import { gameProcessesOf, trackGame } from "./godot.js";
import { isAlive } from "./pid-registry.js";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import { runArgsSection } from "./windowed.js";

/** The runtime fixture game, copied to res://runtime_fixture/. */
export const RUNTIME_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "runtime");
export const RUNTIME_MAIN = "res://runtime_fixture/main.tscn";
export const BRIDGE_AUTOLOAD = "GodotMcpMaxBridge";
export const BRIDGE_LINE = `${BRIDGE_AUTOLOAD}="*res://addons/godot_mcp_max/runtime/game_bridge.gd"`;

/**
 * Errors the fixture game logs on purpose (explode), and the errors a test
 * provokes in execute_game_script.
 */
export const RUNTIME_ALLOWED_ERRORS: RegExp[] = [/Out of bounds get index '3'/];

export interface RuntimeFixtureOptions {
  /** Register the bridge autoload as enabling the plugin does (default true). */
  bridge?: boolean;
  /** Run Multiple Instances with this many games (default: off). */
  instances?: number;
  /**
   * false leaves --headless out of the games' run arguments, so a game opens
   * a window. Only for tests gated by GODOT_MCP_MAX_WINDOWED_TESTS=1.
   */
  headlessGame?: boolean;
}

/**
 * Copies the runtime fixture into a project, registers its autoload (and the
 * bridge autoload, as enabling the plugin in Project Settings does), and
 * makes every game the editor starts run with --headless.
 */
export function addRuntimeFixture(dir: string, options: RuntimeFixtureOptions = {}): void {
  fs.cpSync(RUNTIME_FIXTURE, path.join(dir, "runtime_fixture"), { recursive: true });
  const file = path.join(dir, "project.godot");
  let text = fs.readFileSync(file, "utf8");
  const lines = ['RuntimeState="*res://runtime_fixture/runtime_state.gd"'];
  if (options.bridge !== false) lines.push(BRIDGE_LINE);
  text = text.replace("[autoload]\n\n", `[autoload]\n\n${lines.join("\n")}\n`);
  text += runArgsSection(options.headlessGame !== false);
  fs.writeFileSync(file, text);
  if (options.instances && options.instances > 1) {
    // Read by the editor at startup (verified on Godot 4.7.2); the Debug >
    // Customize Run Instances dialog writes the same keys.
    const config = Array.from({ length: options.instances }, () => ({
      arguments: "",
      features: "",
      override_args: false,
      override_features: false,
    }));
    const metadata = path.join(dir, ".godot", "editor", "project_metadata.cfg");
    fs.mkdirSync(path.dirname(metadata), { recursive: true });
    fs.appendFileSync(
      metadata,
      `\n[debug_options]\n\nmultiple_instances_enabled=true\nrun_instance_count=${options.instances}\nrun_instances_config=${JSON.stringify(config)}\n`,
    );
  }
}

export async function startRuntimeSession(
  options: RuntimeFixtureOptions & { env?: NodeJS.ProcessEnv; mutate?: (dir: string) => void; headlessEditor?: boolean } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addRuntimeFixture(dir, options);
      options.mutate?.(dir);
    },
    {
      ...(options.env ? { env: options.env } : {}),
      ...(options.headlessEditor === false ? { headless: false } : {}),
    },
  );
}

export interface Played {
  playing: boolean;
  pid?: number;
  restarted?: boolean;
  stopped_at_error?: boolean;
}

/** Plays a scene (the fixture main scene by default) and tracks every game process it started. */
export async function playGame(session: ToolSession, scene: string = RUNTIME_MAIN, extra: Record<string, unknown> = {}): Promise<Played> {
  const played = await session.ok<Played>("play_scene", { mode: "custom", path: scene, ...extra });
  expect(played.playing, JSON.stringify(played)).toBe(true);
  trackGames(session);
  return played;
}

/** Records every game process the editor runs right now, so the suite checks that each ends. */
export function trackGames(session: ToolSession): number[] {
  const pids = gameProcessesOf(session.editor.pid);
  for (const pid of pids) trackGame(pid, session.projectDir);
  return pids;
}

/** Waits until every game the editor ran is gone. */
export async function waitGamesGone(pids: number[], timeoutMs = 10_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (pids.some(isAlive) && Date.now() < deadline) await sleep(50);
  expect(pids.filter(isAlive)).toEqual([]);
}

export interface BridgeState {
  playing: boolean;
  /** Payload files the editor wrote (large params) and read (large replies). */
  payload_files: { written: number; read: number };
  sessions: Array<{ id: number; breaked: boolean; hello: Record<string, unknown> | null }>;
}

export async function bridgeState(session: ToolSession): Promise<BridgeState> {
  return session.ok<BridgeState>("internal.bridge_state");
}

/**
 * A bridge autoload line as written by the plugin (Godot 4.7.2 stores the
 * script as a uid:// path) or by addRuntimeFixture (res:// path).
 */
export const BRIDGE_LINE_PATTERN = /^GodotMcpMaxBridge="\*(uid:\/\/[a-z0-9]+|res:\/\/addons\/godot_mcp_max\/runtime\/game_bridge\.gd)"$/;

/** The [autoload] lines of project.godot that name the bridge. */
export function bridgeLines(projectDir: string): string[] {
  return fs
    .readFileSync(path.join(projectDir, "project.godot"), "utf8")
    .split("\n")
    .filter((line) => line.startsWith(`${BRIDGE_AUTOLOAD}=`));
}

/**
 * What the editor and the operating system say about the games of a session,
 * for failure messages: the debugger sessions (breaked or not), each game
 * process's state and CPU use (ps), the machine's load average, and the
 * newest editor and game errors. Never throws; parts that could not be read
 * say so.
 */
export async function gameDiagnostics(session: ToolSession): Promise<string> {
  const parts: string[] = [];
  const ask = async (method: string, params: Record<string, unknown> = {}): Promise<string> => {
    try {
      const reply = await session.client.request(`diag-${method}-${Date.now()}`, method, params, 5_000);
      return JSON.stringify((reply as { result?: unknown; error?: unknown }).result ?? (reply as { error?: unknown }).error);
    } catch (err) {
      return `(no answer: ${String(err)})`;
    }
  };
  parts.push(`bridge_state: ${await ask("internal.bridge_state")}`);
  const games = gameProcessesOf(session.editor.pid);
  let ps = "(no game process)";
  if (games.length > 0) {
    try {
      ps = execFileSync("ps", ["-o", "pid=,stat=,pcpu=,etime=", "-p", games.join(",")], { encoding: "utf8" }).trim();
    } catch (err) {
      ps = `(ps failed: ${String(err)})`;
    }
  }
  parts.push(`game processes (pid stat %cpu elapsed): ${ps}`);
  parts.push(`load average (1, 5, 15 min): ${os.loadavg().map((n) => n.toFixed(2)).join(", ")} on ${os.cpus().length} cores`);
  parts.push(`newest errors: ${(await ask("get_editor_errors", { limit: 8 })).slice(0, 3000)}`);
  return parts.join("\n");
}
