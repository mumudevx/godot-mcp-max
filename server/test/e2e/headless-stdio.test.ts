import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { assertNoEditorsLeft, createTestProject, godotEnv, removeTestProject } from "../helpers/godot.js";
import { addHeadlessFixture, expectNoRunsLeft, godotRunsIn } from "../helpers/headless-tools.js";
import { isAlive } from "../helpers/pid-registry.js";
import { BUILT_SERVER } from "../helpers/paths.js";

/**
 * The headless and export tools through the built stdio server with no
 * editor at all, and the guarantee that no Godot process outlives the
 * server: stopped on SIGTERM by the server, and by the runner's watchdog
 * when the server is killed outright (SIGKILL).
 */

let project: string;

beforeAll(async () => {
  if (!fs.existsSync(BUILT_SERVER)) throw new Error(`${BUILT_SERVER} is missing; run npm run build first.`);
  project = await createTestProject({ mutate: addHeadlessFixture });
});

afterAll(async () => {
  if (project) {
    await expectNoRunsLeft(project);
    removeTestProject(project);
  }
  assertNoEditorsLeft();
});

/** The server's environment: the test home, without the suite's own GODOT_MCP_MAX_* settings. */
function serverEnv(): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(godotEnv())) {
    if (value !== undefined && !key.startsWith("GODOT_MCP_MAX_") && key !== "GODOT_PROJECT") env[key] = value;
  }
  return env;
}

async function connect(): Promise<{ client: Client; transport: StdioClientTransport }> {
  const transport = new StdioClientTransport({
    command: process.execPath,
    // The headless and export toolsets are off in the default (minimal) profile.
    args: [BUILT_SERVER, "--project", project, "--profile", "full"],
    env: serverEnv(),
    stderr: "pipe",
  });
  const client = new Client({ name: "e2e-headless", version: "0.0.0" });
  await client.connect(transport);
  return { client, transport };
}

/** The servers' temp run folders that exist now. */
function runFolders(): Set<string> {
  return new Set(fs.readdirSync(os.tmpdir()).filter((n) => n.startsWith("godot-mcp-max-run-")));
}

function newRunFolders(before: Set<string>): string[] {
  return [...runFolders()].filter((n) => !before.has(n));
}

async function waitFor(condition: () => boolean, timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!condition() && Date.now() < deadline) await new Promise((r) => setTimeout(r, 50));
  expect(condition()).toBe(true);
}

describe("headless and export tools over stdio with no editor", () => {
  it("lists the eight tools and runs code, a scene and the preset reader with no editor anywhere", async () => {
    const { client } = await connect();
    try {
      const names = (await client.listTools()).tools.map((t) => t.name);
      for (const name of ["get_godot_executable", "run_headless_scene", "run_headless_script", "run_gut_tests", "list_export_presets", "get_export_info", "export_project", "export_patch_pck"]) {
        expect(names).toContain(name);
      }
      const exe = (await client.callTool({ name: "get_godot_executable", arguments: {} })) as CallToolResult;
      expect(exe.isError).toBeFalsy();
      expect(exe.structuredContent).toMatchObject({ version: expect.stringMatching(/^4\./) });
      const code = (await client.callTool({ name: "run_headless_script", arguments: { code: 'print("over stdio")\nreturn [1, Vector3(1, 2, 3)]' } })) as CallToolResult;
      expect(code.isError).toBeFalsy();
      expect(code.structuredContent).toMatchObject({ success: true, result: [1, "Vector3(1, 2, 3)"], prints: ["over stdio"], editor: { connected: false } });
      const scene = (await client.callTool({ name: "run_headless_scene", arguments: { scene: "res://headless/quits.tscn" } })) as CallToolResult;
      expect(scene.structuredContent).toMatchObject({ exit_code: 7, ended: "quit", frames_run: 3 });
      const presets = (await client.callTool({ name: "list_export_presets", arguments: {} })) as CallToolResult;
      expect(presets.structuredContent).toEqual({ presets: [], total: 0, file_exists: false });
      // An editor tool still says plainly that there is no editor.
      const info = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
      expect(info.isError).toBe(true);
    } finally {
      await client.close();
    }
    await expectNoRunsLeft(project);
  });

  it("SIGTERM to the server stops a run that would never end and removes its temp folder", async () => {
    const folders = runFolders();
    const { client, transport } = await connect();
    const serverPid = transport.pid as number;
    const pending = client.callTool({ name: "run_headless_scene", arguments: { scene: "res://headless/forever.tscn", timeout_ms: 600_000 } }, undefined, { timeout: 700_000 }).catch((e: unknown) => e);
    await waitFor(() => godotRunsIn(project).length > 0, 30_000);
    const runs = godotRunsIn(project);
    process.kill(serverPid, "SIGTERM");
    await waitFor(() => !isAlive(serverPid), 10_000);
    await waitFor(() => runs.every((pid) => !isAlive(pid)), 5_000);
    await pending;
    await client.close().catch(() => {});
    await expectNoRunsLeft(project);
    expect(newRunFolders(folders)).toEqual([]);
  });

  it("SIGKILL to the server: the run sees its standard input close and ends itself", async () => {
    const folders = runFolders();
    const { client, transport } = await connect();
    const serverPid = transport.pid as number;
    const pending = client.callTool({ name: "run_headless_script", arguments: { code: "await tree.create_timer(600).timeout\nreturn 1", timeout_ms: 600_000 } }, undefined, { timeout: 700_000 }).catch((e: unknown) => e);
    await waitFor(() => godotRunsIn(project).length > 0, 30_000);
    const runs = godotRunsIn(project);
    process.kill(serverPid, "SIGKILL");
    await waitFor(() => !isAlive(serverPid), 10_000);
    await waitFor(() => runs.every((pid) => !isAlive(pid)), 5_000);
    await pending;
    await client.close().catch(() => {});
    await expectNoRunsLeft(project);
    // A killed server cannot remove its run folder; the runner already
    // deleted the files in it. Empty ones older than a day are swept by the
    // next server; this test removes its own.
    for (const name of newRunFolders(folders)) {
      const dir = path.join(os.tmpdir(), name);
      expect(fs.readdirSync(dir)).toEqual([]);
      fs.rmdirSync(dir);
    }
  });
});
