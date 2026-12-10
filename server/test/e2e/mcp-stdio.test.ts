import { spawn } from "node:child_process";
import fs from "node:fs";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import { assertNoEditorsLeft, createTestProject, removeTestProject, startEditor, type GodotEditor } from "../helpers/godot.js";
import { BUILT_SERVER } from "../helpers/paths.js";

let project: string;
const editors: GodotEditor[] = [];
const clients: Client[] = [];

beforeAll(async () => {
  if (!fs.existsSync(BUILT_SERVER)) throw new Error(`${BUILT_SERVER} is missing; run npm run build first.`);
  project = await createTestProject();
});

afterEach(async () => {
  while (clients.length > 0) await clients.pop()?.close();
});

afterAll(async () => {
  for (const editor of editors) await editor.stop();
  if (project) removeTestProject(project);
  assertNoEditorsLeft();
});

function serverEnv(): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !key.startsWith("GODOT_MCP_MAX_") && key !== "GODOT_PROJECT") env[key] = value;
  }
  return env;
}

async function connectClient(extraArgs: string[] = []): Promise<Client> {
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [BUILT_SERVER, "--project", project, ...extraArgs],
    env: serverEnv(),
    stderr: "pipe",
  });
  const client = new Client({ name: "e2e-test", version: "0.0.0" });
  await client.connect(transport);
  clients.push(client);
  return client;
}

function errorText(result: CallToolResult): string {
  expect(result.isError).toBe(true);
  const first = result.content[0];
  return first?.type === "text" ? first.text : "";
}

describe("MCP over stdio against a real editor", () => {
  it("tools/list returns exactly wait_for_editor and get_project_info, with input schemas", async () => {
    const client = await connectClient();
    const { tools } = await client.listTools();
    expect(tools.map((t) => t.name).sort()).toEqual(["get_project_info", "wait_for_editor"]);
    const wait = tools.find((t) => t.name === "wait_for_editor");
    expect(wait?.inputSchema).toMatchObject({
      type: "object",
      properties: { timeout_seconds: { type: "number", minimum: 1, maximum: 600, default: 60 } },
    });
    const info = tools.find((t) => t.name === "get_project_info");
    expect(info?.inputSchema).toMatchObject({ type: "object" });
    expect(Object.keys(info?.inputSchema.properties ?? {})).toEqual([]);
  });

  it("--toolsets with an unknown toolset registers nothing", async () => {
    const client = await connectClient(["--toolsets", "scene"]);
    expect((await client.listTools()).tools).toEqual([]);
  });

  it("wait_for_editor with a 2 s timeout and no editor names the missing endpoint file", async () => {
    const client = await connectClient();
    const started = Date.now();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 2 } })) as CallToolResult;
    const elapsed = Date.now() - started;
    const text = errorText(result);
    const parsed = JSON.parse(text) as { error: { code: string; message: string; hint: string } };
    expect(parsed.error.code).toBe("timeout");
    expect(parsed.error.message).toContain("endpoint_missing");
    expect(parsed.error.message).toContain("endpoint.json");
    expect(parsed.error.hint).toBeTruthy();
    expect(elapsed).toBeGreaterThanOrEqual(1_900);
    expect(elapsed).toBeLessThan(5_000);
  });

  it("wait_for_editor succeeds when the editor starts during a longer wait; both tools return structuredContent", async () => {
    const client = await connectClient();
    const waiting = client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 60 } });
    await new Promise((r) => setTimeout(r, 1_000));
    const editor = await startEditor({ projectDir: project });
    editors.push(editor);
    const result = (await waiting) as CallToolResult;
    expect(result.isError).toBeFalsy();
    const waited = result.structuredContent as Record<string, unknown>;
    expect(waited).toMatchObject({
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: editor.endpoint?.godot_version,
      project_path: project,
      headless: true,
    });
    expect(waited.waited_seconds as number).toBeGreaterThanOrEqual(1);
    const firstBlock = result.content[0];
    expect(firstBlock?.type === "text" && JSON.parse(firstBlock.text)).toEqual(waited);

    const info = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(info.isError).toBeFalsy();
    expect(info.structuredContent).toMatchObject({
      name: "MCP Max Fixture",
      project_path: project,
      main_scene: "res://main.tscn",
      main_scene_uid: "uid://b8mcpmaxmain1",
      autoloads: [
        { name: "Game", path: "res://game.gd", singleton: true },
        { name: "Settings", path: "res://settings.gd", singleton: false },
      ],
      headless: true,
    });
  });

  it("recovers after the editor is killed and restarted mid-session", async () => {
    const client = await connectClient();
    const ok = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(ok.isError).toBeFalsy();
    await editors.pop()?.crash();
    const down = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(JSON.parse(errorText(down)).error.code).toMatch(/^(disconnected|connection_refused)$/);
    const editor = await startEditor({ projectDir: project });
    editors.push(editor);
    const back = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 30 } })) as CallToolResult;
    expect(back.isError).toBeFalsy();
    const again = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(again.isError).toBeFalsy();
    expect((again.structuredContent as { project_path: string }).project_path).toBe(project);
  });

  it("stdout carries nothing but MCP frames", async () => {
    const child = spawn(process.execPath, [BUILT_SERVER, "--project", project], {
      env: serverEnv(),
      stdio: ["pipe", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (d: Buffer) => (stdout += d.toString()));
    child.stderr.on("data", (d: Buffer) => (stderr += d.toString()));
    const send = (msg: unknown): void => {
      child.stdin.write(`${JSON.stringify(msg)}\n`);
    };
    send({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "raw", version: "0" } },
    });
    send({ jsonrpc: "2.0", method: "notifications/initialized" });
    send({ jsonrpc: "2.0", id: 2, method: "tools/list" });
    send({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "get_project_info", arguments: {} } });
    send({ jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "wait_for_editor", arguments: { timeout_seconds: 5 } } });
    send({ jsonrpc: "2.0", id: 5, method: "tools/call", params: { name: "get_project_info", arguments: { unexpected: 1 } } });
    const deadline = Date.now() + 15_000;
    const answered = (): number => [1, 2, 3, 4, 5].filter((id) => new RegExp(`"id":${id}[,}]`).test(stdout)).length;
    while (Date.now() < deadline && answered() < 5) await new Promise((r) => setTimeout(r, 50));
    child.stdin.end();
    await new Promise((resolve) => child.once("exit", resolve));

    const lines = stdout.split("\n").filter((line) => line.length > 0);
    expect(lines.length).toBeGreaterThanOrEqual(5);
    const ids: unknown[] = [];
    for (const line of lines) {
      const msg = JSON.parse(line) as { jsonrpc?: string; id?: unknown };
      expect(msg.jsonrpc).toBe("2.0");
      ids.push(msg.id);
    }
    // Tool calls run concurrently, so responses may arrive in any order.
    expect([...ids].sort()).toEqual([1, 2, 3, 4, 5]);
    expect(stderr).toContain("ready on stdio");
  });
});
