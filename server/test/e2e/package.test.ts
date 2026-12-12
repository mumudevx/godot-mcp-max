import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { afterAll, beforeAll, expect, it } from "vitest";
import { SERVER_VERSION } from "../../src/config.js";
import { PLUGIN_CFG_RES } from "../../src/cli/project-file.js";
import { assertNoEditorsLeft, createTestProject, godotEnv, removeTestProject, startEditor, type GodotEditor } from "../helpers/godot.js";
import { ADDON_DIR, SERVER_ROOT } from "../helpers/paths.js";

/**
 * The npm package as a user gets it: `npm pack` makes the tarball, the
 * tarball is unpacked into a temp folder, `godot-mcp-max install` from that
 * copy puts the addon into a project, and an MCP client reaches a headless
 * editor through the unpacked server. Nothing is published and nothing is
 * downloaded: npm runs with its own empty cache and user config in the temp
 * folder, offline. Installing the tarball's dependencies would need the
 * network, so the unpacked package gets a link to this repository's
 * node_modules instead of an `npm install`.
 */

const run = promisify(execFile);
let temp: string;
let pkg: string;
let project: string;
let editor: GodotEditor | undefined;

/** npm with a private cache and user config, offline, never touching the user's own settings. */
function npmEnv(): NodeJS.ProcessEnv {
  return {
    ...process.env,
    npm_config_cache: path.join(temp, "npm-cache"),
    npm_config_userconfig: path.join(temp, "npmrc"),
    npm_config_offline: "true",
    npm_config_audit: "false",
    npm_config_fund: "false",
    npm_config_update_notifier: "false",
  };
}

function serverEnv(): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(godotEnv())) {
    if (value !== undefined && !key.startsWith("GODOT_MCP_MAX_") && key !== "GODOT_PROJECT") env[key] = value;
  }
  return env;
}

beforeAll(async () => {
  temp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-pack-")));
  fs.writeFileSync(path.join(temp, "npmrc"), "");
  const { stdout } = await run("npm", ["pack", "--json", "--pack-destination", temp], { cwd: SERVER_ROOT, env: npmEnv(), maxBuffer: 64 * 1024 * 1024 });
  const packed = (JSON.parse(stdout) as Array<{ filename: string; files: Array<{ path: string }> }>)[0]!;
  const files = packed.files.map((f) => f.path);
  expect(files).toContain("dist/index.js");
  expect(files).toContain("addons/godot_mcp_max/plugin.cfg");
  expect(files).toContain("LICENSE");
  expect(files).toContain("README.md");
  expect(files.some((f) => f.startsWith("src/") || f.startsWith("test/") || f.endsWith(".map"))).toBe(false);
  const modules = path.join(temp, "prefix", "node_modules");
  fs.mkdirSync(modules, { recursive: true });
  await run("tar", ["-xzf", path.join(temp, packed.filename), "-C", modules]);
  pkg = path.join(modules, "godot-mcp-max");
  fs.renameSync(path.join(modules, "package"), pkg);
  fs.symlinkSync(path.join(SERVER_ROOT, "node_modules"), path.join(pkg, "node_modules"), "dir");

  project = await createTestProject({
    mutate: (dir) => {
      fs.rmSync(path.join(dir, "addons", "godot_mcp_max"), { recursive: true, force: true });
      const file = path.join(dir, "project.godot");
      fs.writeFileSync(file, fs.readFileSync(file, "utf8").replace(`enabled=PackedStringArray("${PLUGIN_CFG_RES}")`, "enabled=PackedStringArray()"));
    },
  });
}, 180_000);

afterAll(async () => {
  await editor?.stop();
  if (project) removeTestProject(project);
  if (temp) fs.rmSync(temp, { recursive: true, force: true });
  assertNoEditorsLeft();
});

it("the packed server installs its addon into a project and answers through a headless editor", async () => {
  const entry = path.join(pkg, "dist", "index.js");
  const manifest = JSON.parse(fs.readFileSync(path.join(pkg, "package.json"), "utf8")) as { bin: Record<string, string> };
  expect(path.join(pkg, manifest.bin["godot-mcp-max"]!)).toBe(entry);
  expect((await run(process.execPath, [entry, "--version"])).stdout.trim()).toBe(SERVER_VERSION);
  const help = (await run(process.execPath, [entry, "--help"])).stdout;
  for (const word of ["install <project>", "doctor", "--profile", "--toolsets", "--version"]) expect(help).toContain(word);

  const installed = await run(process.execPath, [entry, "install", project], { env: serverEnv() });
  expect(installed.stdout).toContain("Copied the addon");
  expect(installed.stdout).toContain(`"${entry}"`);
  expect(installed.stdout).toContain(`node ${entry} --project ${project}`);
  const addon = path.join(project, "addons", "godot_mcp_max");
  const list = (dir: string): string[] => (fs.readdirSync(dir, { recursive: true }) as string[]).sort();
  expect(list(addon)).toEqual(list(ADDON_DIR));
  expect(fs.readFileSync(path.join(addon, "plugin.gd"), "utf8")).toBe(fs.readFileSync(path.join(ADDON_DIR, "plugin.gd"), "utf8"));

  editor = await startEditor({ projectDir: project });
  const transport = new StdioClientTransport({ command: process.execPath, args: [entry, "--project", project], env: serverEnv(), stderr: "pipe" });
  const client = new Client({ name: "e2e-package", version: "0.0.0" });
  await client.connect(transport);
  try {
    const waited = (await client.callTool({ name: "wait_for_editor", arguments: { timeout_seconds: 60 } })) as CallToolResult;
    expect(waited.isError, JSON.stringify(waited)).toBeFalsy();
    expect(waited.structuredContent).toMatchObject({ plugin_version: SERVER_VERSION });
    const info = (await client.callTool({ name: "get_project_info", arguments: {} })) as CallToolResult;
    expect(info.isError, JSON.stringify(info)).toBeFalsy();
    expect(info.structuredContent).toMatchObject({ name: "MCP Max Fixture", project_path: project });
    expect((info.structuredContent as { enabled_plugins: string[] }).enabled_plugins).toContain(PLUGIN_CFG_RES);
  } finally {
    await client.close();
  }

  const doctor = await run(process.execPath, [entry, "doctor", "--project", project], { env: serverEnv() });
  expect(doctor.stdout).toMatch(/^ok {4}addon /m);
  expect(doctor.stdout).toMatch(/^ok {4}editor /m);
  expect(doctor.stdout).not.toMatch(/^fail/m);
}, 240_000);
