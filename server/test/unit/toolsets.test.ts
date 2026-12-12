import fs from "node:fs";
import path from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { ToolListChangedNotificationSchema, type CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterEach, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { ConfigError, PACKAGE_ROOT, parseArgs, SERVER_VERSION, type ServerConfig } from "../../src/config.js";
import { PROFILES, TOOLSET_PURPOSES } from "../../src/profiles.js";
import { ALL_TOOLS, createServer } from "../../src/server.js";
import { toolsetNames } from "../../src/tools/manifest.js";

const cleanups: Array<() => Promise<void> | void> = [];
afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()?.();
});

function config(argv: string[] = [], env: NodeJS.ProcessEnv = {}): ServerConfig {
  const parsed = parseArgs(argv, env, process.cwd());
  if (parsed.kind !== "run") throw new Error("expected run");
  return parsed.config;
}

async function connect(argv: string[] = [], env: NodeJS.ProcessEnv = {}): Promise<{ client: Client; notifications: number[] }> {
  const editor = new EditorClient({ locateProject: () => "/nowhere" });
  cleanups.push(() => editor.close());
  const created = createServer(config(argv, env), { editor, log: () => {} });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await created.server.connect(serverTransport);
  const client = new Client({ name: "unit-test", version: "0.0.0" });
  const notifications: number[] = [];
  client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
    notifications.push(Date.now());
  });
  await client.connect(clientTransport);
  cleanups.push(() => client.close());
  return { client, notifications };
}

const stable = ALL_TOOLS.filter((t) => t.status === "stable");
const ALWAYS = ["list_toolsets", "enable_toolsets", "find_tools", "call_tool"];
function namesOf(toolsets: readonly string[]): string[] {
  return stable.filter((t) => toolsets.includes(t.toolset) || ALWAYS.includes(t.name)).map((t) => t.name);
}
async function listed(client: Client): Promise<string[]> {
  return (await client.listTools()).tools.map((t) => t.name);
}
function structured(result: unknown): Record<string, unknown> {
  const r = result as CallToolResult;
  expect(r.isError, JSON.stringify(r)).toBeFalsy();
  return r.structuredContent as Record<string, unknown>;
}

describe("profiles", () => {
  it("every toolset has a purpose and every profile names known toolsets", () => {
    const known = toolsetNames(ALL_TOOLS);
    expect(Object.keys(TOOLSET_PURPOSES).sort()).toEqual(known);
    for (const [name, profile] of Object.entries(PROFILES)) {
      if (profile.toolsets === "all") continue;
      for (const t of profile.toolsets) expect(known, `${name}: ${t}`).toContain(t);
    }
  });

  it("each profile lists its toolsets' tools plus the four always-on tools", async () => {
    for (const [name, profile] of Object.entries(PROFILES)) {
      const { client } = await connect(["--profile", name]);
      const expected = profile.toolsets === "all" ? stable.map((t) => t.name) : namesOf(profile.toolsets);
      expect(await listed(client), name).toEqual(expected);
    }
    expect(namesOf(PROFILES.minimal!.toolsets as string[])).toHaveLength(70);
    expect(stable).toHaveLength(210);
  });

  it("the profile comes from GODOT_MCP_MAX_PROFILE too; the flag wins", async () => {
    expect(config([], { GODOT_MCP_MAX_PROFILE: "ci" }).toolsets).toEqual(["headless", "export", "testing", "analysis"]);
    expect(config(["--profile", "minimal"], { GODOT_MCP_MAX_PROFILE: "ci" }).toolsets).toEqual(["core", "scene", "script", "editor"]);
    expect(config(["--profile=full"]).toolsets).toBeUndefined();
    // Neither a profile nor toolsets: the default profile, minimal.
    expect(config([]).toolsets).toEqual(["core", "scene", "script", "editor"]);
    expect(config([]).profile).toBe("minimal");
  });

  it("--toolsets alone replaces; with a profile it adds", async () => {
    expect(config(["--toolsets", "visual"]).toolsets).toEqual(["visual"]);
    expect(config(["--profile", "minimal", "--toolsets", "visual,scene"]).toolsets).toEqual(["core", "scene", "script", "editor", "visual"]);
    expect(config(["--profile", "full", "--toolsets", "visual"]).toolsets).toBeUndefined();
    expect(config(["--profile", "ci"], { GODOT_MCP_MAX_TOOLSETS: "lookdev" }).toolsets).toEqual(["headless", "export", "testing", "analysis", "lookdev"]);
    const { client } = await connect(["--toolsets", "headless"]);
    expect(await listed(client)).toEqual(namesOf(["headless"]));
  });

  it("an unknown profile is a configuration error naming the known ones", () => {
    expect(() => parseArgs(["--profile", "tiny"], {}, process.cwd())).toThrow(ConfigError);
    expect(() => parseArgs([], { GODOT_MCP_MAX_PROFILE: "tiny" }, process.cwd())).toThrow(/Known profiles: minimal, 2d, 3d, ci, full/);
  });
});

describe("list_toolsets and enable_toolsets", () => {
  it("list_toolsets reports every toolset with its count, purpose and state", async () => {
    const { client } = await connect(["--profile", "minimal"]);
    const result = structured(await client.callTool({ name: "list_toolsets", arguments: {} }));
    const toolsets = result.toolsets as Array<{ name: string; tools: number; enabled: boolean; purpose: string }>;
    expect(result.profile).toBe("minimal");
    expect(toolsets.map((t) => t.name)).toEqual(Object.keys(TOOLSET_PURPOSES));
    expect(toolsets.filter((t) => t.enabled).map((t) => t.name)).toEqual(["core", "scene", "script", "editor"]);
    expect(toolsets.find((t) => t.name === "core")).toMatchObject({ tools: 17, enabled: true });
    expect(toolsets.find((t) => t.name === "vfx")).toMatchObject({ tools: 6, enabled: false });
    for (const t of toolsets) expect(t.purpose.length).toBeGreaterThan(20);
    expect(result.enabled_tools).toBe(70);
    expect(result.total_tools).toBe(210);
    expect(Object.keys(result.profiles as object)).toEqual(["minimal", "2d", "3d", "ci", "full"]);
  });

  it("enable_toolsets changes the list and sends one tools/list_changed per call", async () => {
    const { client, notifications } = await connect(["--profile", "minimal"]);
    const before = await listed(client);
    expect(before).not.toContain("create_vfx");
    const on = structured(await client.callTool({ name: "enable_toolsets", arguments: { enable: ["vfx", "lookdev"] } }));
    expect(on).toMatchObject({ enabled: ["lookdev", "vfx"], disabled: [], tools_before: 70, tools_after: 84 });
    await expect.poll(() => notifications.length).toBe(1);
    const after = await listed(client);
    expect(after).toEqual(namesOf(["core", "scene", "script", "editor", "lookdev", "vfx"]));

    const off = structured(await client.callTool({ name: "enable_toolsets", arguments: { disable: ["core", "scene"] } }));
    expect(off).toMatchObject({ enabled: [], disabled: ["core", "scene"] });
    await expect.poll(() => notifications.length).toBe(2);
    const reduced = await listed(client);
    expect(reduced).toContain("list_toolsets");
    expect(reduced).toContain("enable_toolsets");
    expect(reduced).not.toContain("get_project_info");

    // Nothing changes: no notification.
    structured(await client.callTool({ name: "enable_toolsets", arguments: { disable: ["core"] } }));
    const profile = structured(await client.callTool({ name: "enable_toolsets", arguments: { profile: "full" } }));
    expect(profile.tools_after).toBe(210);
    await expect.poll(() => notifications.length).toBe(3);
    expect(await listed(client)).toEqual(stable.map((t) => t.name));
  });

  it("a call to a tool whose toolset is off is refused with the hint to enable it", async () => {
    const { client } = await connect(["--profile", "ci"]);
    const result = (await client.callTool({ name: "create_vfx", arguments: { recipe: "torch" } })) as CallToolResult;
    expect(result.isError).toBe(true);
    const error = (result.structuredContent as { error: { code: string; hint: string; data: unknown } }).error;
    expect(error.code).toBe("toolset_disabled");
    expect(error.hint).toContain('enable_toolsets with {"enable": ["vfx"]}');
    expect(error.data).toEqual({ toolset: "vfx" });
  });

  it("unknown toolsets and profiles are refused and change nothing", async () => {
    const { client, notifications } = await connect(["--profile", "minimal"]);
    const bad = (await client.callTool({ name: "enable_toolsets", arguments: { enable: ["vfx", "sound"] } })) as CallToolResult;
    expect(bad.isError).toBe(true);
    expect((bad.structuredContent as { error: { code: string; message: string } }).error).toMatchObject({ code: "invalid_params", message: expect.stringContaining("sound") });
    const badProfile = (await client.callTool({ name: "enable_toolsets", arguments: { profile: "tiny" } })) as CallToolResult;
    expect(badProfile.isError).toBe(true);
    const empty = (await client.callTool({ name: "enable_toolsets", arguments: {} })) as CallToolResult;
    expect(empty.isError).toBe(true);
    expect(await listed(client)).toEqual(namesOf(["core", "scene", "script", "editor"]));
    expect(notifications).toHaveLength(0);
  });

  it("the listing carries no $schema dialect or default execution marker", async () => {
    const { client } = await connect(["--profile", "full"]);
    for (const tool of (await client.listTools()).tools) {
      expect(tool.inputSchema).not.toHaveProperty("$schema");
      expect(tool).not.toHaveProperty("execution");
    }
  });
});

describe("one version", () => {
  it("plugin.cfg carries package.json's version, which the server reports", () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(PACKAGE_ROOT, "package.json"), "utf8")) as { version: string; license?: string };
    const cfg = fs.readFileSync(path.join(PACKAGE_ROOT, "..", "addons", "godot_mcp_max", "plugin.cfg"), "utf8");
    expect(/^version="([^"]+)"$/m.exec(cfg)?.[1]).toBe(pkg.version);
    expect(SERVER_VERSION).toBe(pkg.version);
    expect(pkg).not.toHaveProperty("license");
    const pluginGd = fs.readFileSync(path.join(PACKAGE_ROOT, "..", "addons", "godot_mcp_max", "plugin.gd"), "utf8");
    expect(pluginGd).not.toMatch(/PLUGIN_VERSION\s*:\s*String\s*=\s*"/);
  });
});
