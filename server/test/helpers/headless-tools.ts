import fs from "node:fs";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { expect } from "vitest";
import { parseArgs } from "../../src/config.js";
import { createServer } from "../../src/server.js";
import { godotEnv } from "./godot.js";
import { isAlive, processesInProject } from "./pid-registry.js";
import { SERVER_ROOT } from "./paths.js";

/**
 * An in-process MCP server for the headless and export tools: the real
 * server (createServer) behind an in-memory transport, started with the
 * isolated test environment (godotEnv) as its environment, so every Godot
 * process it starts gets the test HOME. Those processes run with
 * "--path <project>" on their command line, so the pid registry's sweep
 * finds them by the test project.
 */
export class HeadlessSession {
  private constructor(
    readonly client: Client,
    readonly projectDir: string,
    private readonly closeServer: () => Promise<void>,
  ) {}

  static async start(projectDir: string, options: { argv?: string[]; env?: NodeJS.ProcessEnv } = {}): Promise<HeadlessSession> {
    const env = godotEnv(options.env);
    // GODOT_BIN of the test run is the Godot the server should use too.
    // The default profile is minimal; the headless and export toolsets are off in it.
    const argv = options.argv ?? [];
    const chosen = argv.some((a) => a.startsWith("--profile") || a.startsWith("--toolsets"));
    const parsed = parseArgs(["--project", projectDir, ...(chosen ? [] : ["--profile", "full"]), ...argv], env, projectDir);
    if (parsed.kind !== "run") throw new Error("expected run");
    const created = createServer(parsed.config, { log: () => {} });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    await created.server.connect(serverTransport);
    const client = new Client({ name: "headless-test", version: "0.0.0" });
    await client.connect(clientTransport);
    return new HeadlessSession(client, projectDir, async () => {
      await client.close();
      created.editor.close();
      await created.server.close();
    });
  }

  async call(name: string, args: Record<string, unknown> = {}, timeoutMs = 700_000): Promise<CallToolResult> {
    return (await this.client.callTool({ name, arguments: args }, undefined, { timeout: timeoutMs })) as CallToolResult;
  }

  /** Calls a tool that must succeed and returns its structured result. */
  async ok<T = Record<string, unknown>>(name: string, args: Record<string, unknown> = {}): Promise<T> {
    const result = await this.call(name, args);
    expect(result.isError, `${name} ${JSON.stringify(args)} -> ${JSON.stringify(result.structuredContent).slice(0, 1500)}`).toBeFalsy();
    return result.structuredContent as T;
  }

  /** Calls a tool that must fail and returns its error. */
  async fail(name: string, args: Record<string, unknown> = {}): Promise<{ code: string; message: string; hint?: string; data?: Record<string, unknown> }> {
    const result = await this.call(name, args);
    expect(result.isError, `${name} ${JSON.stringify(args)} should fail -> ${JSON.stringify(result.structuredContent).slice(0, 800)}`).toBe(true);
    return (result.structuredContent as { error: { code: string; message: string; hint?: string; data?: Record<string, unknown> } }).error;
  }

  async close(): Promise<void> {
    await this.closeServer();
  }
}

/** Godot processes running in the project right now (found by its path on their command line). */
export function godotRunsIn(projectDir: string): number[] {
  return processesInProject(projectDir).filter(isAlive);
}

/** Waits until no Godot process runs in the project; fails after timeoutMs. */
export async function expectNoRunsLeft(projectDir: string, timeoutMs = 5_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (godotRunsIn(projectDir).length > 0 && Date.now() < deadline) await new Promise((r) => setTimeout(r, 50));
  expect(godotRunsIn(projectDir)).toEqual([]);
}

/** Where `npm run fetch:gut` puts the pinned GUT release. */
export const GUT_CACHE = path.join(SERVER_ROOT, ".cache", "gut", "9.7.1", "gut");

export function gutAvailable(): boolean {
  return fs.existsSync(path.join(GUT_CACHE, "gut_cmdln.gd"));
}

/** Writes a file below the project, creating folders. */
export function write(projectDir: string, rel: string, text: string): void {
  const file = path.join(projectDir, rel);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

/** Scenes and scripts the headless tests run. */
export function addHeadlessFixture(dir: string): void {
  write(
    dir,
    "headless/quits.gd",
    `extends Node2D\n\nvar ticks: int = 0\n\nfunc _ready() -> void:\n\tprint("quits: ready ", OS.get_cmdline_user_args())\n\tpush_warning("quits: a warning")\n\nfunc _process(_delta: float) -> void:\n\tticks += 1\n\tposition.x = ticks * 10.0\n\tif ticks == 3:\n\t\tprint("quits: done")\n\t\tget_tree().quit(7)\n`,
  );
  write(
    dir,
    "headless/quits.tscn",
    `[gd_scene format=3]\n\n[ext_resource type="Script" path="res://headless/quits.gd" id="1"]\n\n[node name="Quits" type="Node2D"]\nscript = ExtResource("1")\n\n[node name="Child" type="Node2D" parent="."]\nposition = Vector2(4, 5)\n`,
  );
  write(
    dir,
    "headless/forever.gd",
    `extends Node\n\nvar frames: int = 0\nvar elapsed: float = 0.0\n\nfunc _ready() -> void:\n\tprint("forever: ready")\n\nfunc _process(delta: float) -> void:\n\tframes += 1\n\telapsed += delta\n`,
  );
  write(
    dir,
    "headless/forever.tscn",
    `[gd_scene format=3]\n\n[ext_resource type="Script" path="res://headless/forever.gd" id="1"]\n\n[node name="Forever" type="Node"]\nscript = ExtResource("1")\n`,
  );
  write(
    dir,
    "headless/errors.gd",
    `extends Node\n\nfunc _ready() -> void:\n\tpush_error("errors: pushed")\n\tvar missing: Variant = null\n\tprint("errors: before")\n\tmissing.call("nothing")\n`,
  );
  write(
    dir,
    "headless/errors.tscn",
    `[gd_scene format=3]\n\n[ext_resource type="Script" path="res://headless/errors.gd" id="1"]\n\n[node name="Errors" type="Node"]\nscript = ExtResource("1")\n`,
  );
  write(
    dir,
    "headless/writes.gd",
    `extends Node\n\nfunc _ready() -> void:\n\tvar file: FileAccess = FileAccess.open("res://headless/written.txt", FileAccess.WRITE)\n\tfile.store_string("written by a headless run")\n\tfile.close()\n\tget_tree().quit()\n`,
  );
  write(
    dir,
    "headless/writes.tscn",
    `[gd_scene format=3]\n\n[ext_resource type="Script" path="res://headless/writes.gd" id="1"]\n\n[node name="Writes" type="Node"]\nscript = ExtResource("1")\n`,
  );
  write(
    dir,
    "headless/main_loop.gd",
    `extends SceneTree\n\nfunc _initialize() -> void:\n\tprint("main loop: args ", OS.get_cmdline_user_args())\n\tprint("main loop: has Game ", root.has_node("Game"))\n\tquit(3)\n`,
  );
  write(dir, "headless/broken_loop.gd", `extends SceneTree\n\nfunc _initialize() -> void:\n\tvar x: int = "text"\n\tquit()\n`);
}
