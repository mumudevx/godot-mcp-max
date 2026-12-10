import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { afterEach, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { parseArgs, type ServerConfig } from "../../src/config.js";
import { createServer } from "../../src/server.js";
import { defineTool, type ToolDefinition } from "../../src/tools/manifest.js";
import { FakeEditor, type FakeEditorOptions } from "../helpers/fake-editor.js";

const cleanups: Array<() => Promise<void> | void> = [];

afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()?.();
});

function config(argv: string[] = [], env: NodeJS.ProcessEnv = {}): ServerConfig {
  const parsed = parseArgs(argv, env, process.cwd());
  if (parsed.kind !== "run") throw new Error("expected run");
  return parsed.config;
}

async function connect(
  options: { fake?: FakeEditorOptions; argv?: string[]; env?: NodeJS.ProcessEnv; tools?: ToolDefinition[]; noFake?: boolean } = {},
): Promise<{ client: Client; fake: FakeEditor; editor: EditorClient; logs: string[] }> {
  const fake = await FakeEditor.start(options.fake ?? {});
  cleanups.push(() => fake.dispose());
  const editor = new EditorClient({ locateProject: () => fake.projectDir });
  cleanups.push(() => editor.close());
  const logs: string[] = [];
  const created = createServer(config(options.argv, options.env), {
    editor,
    log: (m) => logs.push(m),
    ...(options.tools ? { tools: options.tools } : {}),
  });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await created.server.connect(serverTransport);
  const client = new Client({ name: "unit-test", version: "0.0.0" });
  await client.connect(clientTransport);
  cleanups.push(() => client.close());
  return { client, fake, editor, logs };
}

function errorOf(result: CallToolResult): { code: string; message: string; hint?: string } {
  expect(result.isError).toBe(true);
  const first = result.content[0];
  if (first?.type !== "text") throw new Error("expected a text block");
  return (JSON.parse(first.text) as { error: { code: string; message: string; hint?: string } }).error;
}

describe("MCP server over the fake editor", () => {
  it("lists the two M0 tools with input schemas", async () => {
    const { client } = await connect();
    const { tools } = await client.listTools();
    expect(tools.map((t) => t.name)).toEqual(["wait_for_editor", "get_project_info"]);
    const wait = tools.find((t) => t.name === "wait_for_editor");
    expect(wait?.inputSchema.properties).toHaveProperty("timeout_seconds");
    expect(wait?.title).toBe("Wait for the Godot editor");
  });

  it("returns structuredContent and the same JSON as text", async () => {
    const { client } = await connect();
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(result.isError).toBeFalsy();
    expect(result.structuredContent).toMatchObject({ name: "Fake" });
    const first = result.content[0];
    expect(first?.type === "text" && JSON.parse(first.text)).toEqual(result.structuredContent);
  });

  it("turns editor errors into isError results with code, message and hint", async () => {
    const { client, fake } = await connect();
    fake.on("get_project_info", () => ({ error: { code: "editor_busy", message: "Importing.", hint: "Wait." } }));
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(errorOf(result)).toEqual({ code: "editor_busy", message: "Importing.", hint: "Wait." });
  });

  it("never sends input that fails the schema to the editor", async () => {
    const { client, fake } = await connect();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 0 } })) as CallToolResult;
    expect(result.isError).toBe(true);
    const tooBig = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: "x" } })) as CallToolResult;
    expect(tooBig.isError).toBe(true);
    expect(fake.helloCount).toBe(0);
    expect(fake.requests).toHaveLength(0);
  });

  it("wait_for_editor returns hello fields plus waited_seconds", async () => {
    const { client, fake } = await connect();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: {} })) as CallToolResult;
    expect(result.structuredContent).toMatchObject({
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: "4.7.2-stable",
      project_path: fake.projectDir,
      headless: true,
    });
    expect(typeof (result.structuredContent as { waited_seconds: number }).waited_seconds).toBe("number");
  });

  it("wait_for_editor names the last reason on timeout", async () => {
    const { client, fake } = await connect();
    fake.removeEndpoint();
    const started = Date.now();
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 1 } })) as CallToolResult;
    const elapsed = Date.now() - started;
    const error = errorOf(result);
    expect(error.code).toBe("timeout");
    expect(error.message).toContain("endpoint_missing");
    expect(elapsed).toBeGreaterThanOrEqual(900);
    expect(elapsed).toBeLessThan(2_500);
  });

  it("wait_for_editor reports unauthorized as the last reason when the token is wrong", async () => {
    const { client, fake } = await connect();
    fake.writeEndpoint({ token: "0".repeat(64) });
    const result = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 1 } })) as CallToolResult;
    const error = errorOf(result);
    expect(error.code).toBe("timeout");
    expect(error.message).toContain("(unauthorized)");
  });

  it("wait_for_editor succeeds once the editor appears", async () => {
    const { client, fake } = await connect();
    await fake.stopListening();
    fake.removeEndpoint();
    const pending = client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 10 } });
    await new Promise((r) => setTimeout(r, 1_200));
    await fake.listen();
    const result = (await pending) as CallToolResult;
    expect(result.isError).toBeFalsy();
    expect((result.structuredContent as { waited_seconds: number }).waited_seconds).toBeGreaterThanOrEqual(1);
  });

  it("refuses a tool when the editor is older than minGodot", async () => {
    const { client, fake } = await connect({ fake: { godotVersion: "4.4.1-stable" } });
    const result = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(errorOf(result).code).toBe("unsupported_version");
    expect(fake.requests).toHaveLength(0);
  });

  it("applies the toolset filter and the wip flag", async () => {
    const extra = [
      defineTool({ name: "wip_tool", toolset: "core", status: "wip", title: "w", description: "w", input: z.object({}), handler: async () => ({}) }),
      defineTool({ name: "scene_tool", toolset: "scene", status: "stable", title: "s", description: "s", input: z.object({}), handler: async () => ({}) }),
    ];
    const hidden = await connect({ tools: extra, argv: ["--toolsets", "scene"] });
    expect((await hidden.client.listTools()).tools.map((t) => t.name)).toEqual(["scene_tool"]);
    const shown = await connect({ tools: extra, env: { GODOT_MCP_MAX_INCLUDE_WIP: "1" } });
    expect((await shown.client.listTools()).tools.map((t) => t.name)).toEqual(["wip_tool", "scene_tool"]);
  });

  it("refuses to start with duplicate tool names", () => {
    const dup = defineTool({ name: "get_project_info", toolset: "core", status: "stable", title: "d", description: "d", input: z.object({}), handler: async () => ({}) });
    const editor = new EditorClient({ locateProject: () => "/nowhere" });
    expect(() => createServer(config(), { editor, tools: [dup, dup] })).toThrow(/Duplicate tool name/);
  });
});
