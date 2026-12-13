import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { install, InstallError, editorsOnProject, clientConfiguration, addonSource } from "../../src/cli/install.js";
import { BRIDGE_VALUE, enablePlugin, PLUGIN_CFG_RES, ProjectFileError } from "../../src/cli/project-file.js";
import { runDoctor, type Check } from "../../src/cli/doctor.js";
import { SERVER_VERSION, parseArgs, ConfigError } from "../../src/config.js";
import { ADDON_DIR, FIXTURE_PROJECT } from "../helpers/paths.js";

const temps: string[] = [];
afterEach(() => {
  while (temps.length > 0) fs.rmSync(temps.pop() as string, { recursive: true, force: true });
});

function tempDir(): string {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-unit-install-")));
  temps.push(dir);
  return dir;
}

const BARE = `; Engine configuration file.
; It's best edited using the editor UI and not directly,

config_version=5

[application]

config/name="Bare"
config/features=PackedStringArray("4.7", "Forward Plus")

[display]

window/size/viewport_width=1280

[input]

jump={
"deadzone": 0.2,
"events": []
}

[rendering]

renderer/rendering_method="forward_plus"
`;

/** A project folder with the given project.godot and no addon. */
function project(text: string = BARE): string {
  const dir = tempDir();
  fs.writeFileSync(path.join(dir, "project.godot"), text);
  fs.writeFileSync(path.join(dir, "icon.txt"), "unrelated");
  return dir;
}

/** Every file below a folder with its bytes, for before/after comparisons. */
function snapshot(dir: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const entry of fs.readdirSync(dir, { recursive: true, withFileTypes: true })) {
    if (!entry.isFile()) continue;
    const full = path.join(entry.parentPath, entry.name);
    out[path.relative(dir, full)] = fs.readFileSync(full, "base64");
  }
  return out;
}

describe("project.godot edits", () => {
  it("adds both sections in name order and keeps every other byte", () => {
    const result = enablePlugin(BARE);
    expect(result.changes).toHaveLength(2);
    const expected = BARE.replace(
      "[display]",
      `[autoload]\n\nGodotMcpMaxBridge="${BRIDGE_VALUE}"\n\n[display]`,
    ).replace("[input]", `[editor_plugins]\n\nenabled=PackedStringArray("${PLUGIN_CFG_RES}")\n\n[input]`);
    expect(result.text).toBe(expected);
  });

  it("appends to existing lines and sections, keeping CRLF line endings", () => {
    const text = [
      "config_version=5",
      "",
      "[autoload]",
      "",
      'Game="*res://game.gd"',
      "",
      "[editor_plugins]",
      "",
      'enabled=PackedStringArray("res://addons/other/plugin.cfg")',
      "",
    ].join("\r\n");
    const result = enablePlugin(text);
    expect(result.text).toBe(
      [
        "config_version=5",
        "",
        "[autoload]",
        "",
        'Game="*res://game.gd"',
        `GodotMcpMaxBridge="${BRIDGE_VALUE}"`,
        "",
        "[editor_plugins]",
        "",
        `enabled=PackedStringArray("res://addons/other/plugin.cfg", "${PLUGIN_CFG_RES}")`,
        "",
      ].join("\r\n"),
    );
  });

  it("fills an empty plugin list, appends at the end, and changes nothing when already enabled", () => {
    const empty = "config_version=5\n\n[editor_plugins]\n\nenabled=PackedStringArray()\n";
    expect(enablePlugin(empty).text).toBe(
      `config_version=5\n\n[autoload]\n\nGodotMcpMaxBridge="${BRIDGE_VALUE}"\n\n[editor_plugins]\n\nenabled=PackedStringArray("${PLUGIN_CFG_RES}")\n`,
    );
    const noTrailing = "config_version=5\n\n[application]\n\nconfig/name=\"x\"";
    const appended = enablePlugin(noTrailing).text;
    expect(appended.startsWith(`${noTrailing}\n\n[autoload]`)).toBe(true);
    expect(appended).toContain(`[editor_plugins]\n\nenabled=PackedStringArray("${PLUGIN_CFG_RES}")`);
    expect(appended.endsWith("\n")).toBe(false);
    const fixture = fs.readFileSync(path.join(FIXTURE_PROJECT, "project.godot"), "utf8");
    const once = enablePlugin(fixture);
    const twice = enablePlugin(once.text);
    expect(twice.changes).toEqual([]);
    expect(twice.text).toBe(once.text);
  });

  it("refuses a file that is not a Godot 4 project file or an unreadable plugin line", () => {
    expect(() => enablePlugin("config_version=4\n")).toThrow(ProjectFileError);
    expect(() => enablePlugin("config_version=5\n\n[editor_plugins]\n\nenabled=[\"x\"]\n")).toThrow(/Cannot read/);
  });
});

describe("install", () => {
  it("copies the addon into a fresh project, enables it with the minimal edit and prints the client configuration", () => {
    const dir = project();
    const before = snapshot(dir);
    const report = install({ project: dir, force: false, enable: true }, { listing: "" });
    expect(report.addon).toBe("copied");
    expect(report.version).toBe(SERVER_VERSION);
    expect(snapshot(report.addon_dir)).toEqual(snapshot(ADDON_DIR));
    const after = snapshot(dir);
    for (const [file, bytes] of Object.entries(before)) {
      if (file !== "project.godot") expect(after[file], file).toBe(bytes);
    }
    expect(Object.keys(after).filter((f) => !f.startsWith(path.join("addons", "godot_mcp_max")))).toEqual(Object.keys(before));
    expect(fs.readFileSync(path.join(dir, "project.godot"), "utf8")).toBe(enablePlugin(BARE).text);
    const text = report.lines.join("\n");
    expect(text).toContain('"mcpServers"');
    expect(text).toContain(`"--project",\n        "${dir}"`);
    expect(text).toMatch(/As a plain command line:\n\n {2}node \S+ --project /);
  });

  it("a second run with the same version keeps the files and changes nothing", () => {
    const dir = project();
    install({ project: dir, force: false, enable: true }, { listing: "" });
    fs.writeFileSync(path.join(dir, "addons", "godot_mcp_max", "local-note.txt"), "mine");
    const before = snapshot(dir);
    const report = install({ project: dir, force: false, enable: true }, { listing: "" });
    expect(report.addon).toBe("kept");
    expect(report.project_changes).toEqual([]);
    expect(snapshot(dir)).toEqual(before);
  });

  it("refuses a different version without --force and replaces it with --force", () => {
    const dir = project();
    const target = path.join(dir, "addons", "godot_mcp_max");
    fs.mkdirSync(target, { recursive: true });
    fs.writeFileSync(path.join(target, "plugin.cfg"), '[plugin]\n\nname="Godot MCP Max"\nversion="0.0.9"\nscript="plugin.gd"\n');
    fs.writeFileSync(path.join(target, "old.gd"), "extends Node\n");
    const before = snapshot(dir);
    expect(() => install({ project: dir, force: false, enable: true }, { listing: "" })).toThrow(/version 0\.0\.9.*--force/);
    expect(snapshot(dir)).toEqual(before);
    const report = install({ project: dir, force: true, enable: true }, { listing: "" });
    expect(report).toMatchObject({ addon: "replaced", previous_version: "0.0.9" });
    expect(fs.existsSync(path.join(target, "old.gd"))).toBe(false);
    expect(snapshot(target)).toEqual(snapshot(ADDON_DIR));
  });

  it("--no-enable copies the addon and leaves project.godot alone", () => {
    const dir = project();
    const report = install({ project: dir, force: false, enable: false }, { listing: "" });
    expect(report.project_changes).toEqual([]);
    expect(fs.readFileSync(path.join(dir, "project.godot"), "utf8")).toBe(BARE);
    expect(report.lines.join("\n")).toContain("--no-enable");
  });

  it("refuses while an editor has the project open, unless --force", () => {
    const dir = project();
    const listing = `  4242 /Applications/Godot.app/Contents/MacOS/Godot --path ${dir} --editor\n  4243 /usr/bin/vim notes.txt\n`;
    expect(editorsOnProject(dir, listing)).toEqual([4242]);
    expect(editorsOnProject(dir, `  4244 godot --path ${dir} --import\n`)).toEqual([]);
    expect(editorsOnProject(dir, `  4245 godot ${path.join(dir, "project.godot")}\n`)).toEqual([4245]);
    const before = snapshot(dir);
    expect(() => install({ project: dir, force: false, enable: true }, { listing })).toThrow(/editor has this project open \(pid 4242\)/);
    expect(snapshot(dir)).toEqual(before);
    const forced = install({ project: dir, force: true, enable: true }, { listing });
    expect(forced.project_changes).toHaveLength(2);
  });

  it("refuses a folder that is not a Godot project", () => {
    const dir = tempDir();
    expect(() => install({ project: dir, force: false, enable: true }, { listing: "" })).toThrow(InstallError);
    expect(() => install({ project: dir, force: false, enable: true }, { listing: "" })).toThrow(/not a Godot project/);
    expect(fs.readdirSync(dir)).toEqual([]);
  });

  it("accepts the path to project.godot and finds the addon in the repository checkout", () => {
    const dir = project();
    const report = install({ project: path.join(dir, "project.godot"), force: false, enable: true }, { listing: "" });
    expect(report.project).toBe(dir);
    expect(addonSource()).toBe(ADDON_DIR);
  });

  it("parses the install and doctor subcommands", () => {
    expect(parseArgs(["install", "game", "--force", "--no-enable"], {}, "/work")).toEqual({
      kind: "install",
      args: { project: "/work/game", force: true, enable: false },
    });
    expect(parseArgs(["doctor", "--project", "game"], {}, "/work")).toEqual({ kind: "doctor", args: { project: "/work/game" } });
    expect(() => parseArgs(["install"], {}, "/work")).toThrow(ConfigError);
    expect(() => parseArgs(["install", "a", "b"], {}, "/work")).toThrow(ConfigError);
    expect(() => parseArgs(["doctor", "--frobnicate"], {}, "/work")).toThrow(ConfigError);
    const fromNpx = clientConfiguration("/p", "/x/_npx/1/node_modules/godot-mcp-max/dist/index.js").join("\n");
    expect(fromNpx).toContain('"command": "npx"');
    expect(fromNpx).toContain(`https://github.com/mumudevx/godot-mcp-max/releases/download/v${SERVER_VERSION}/godot-mcp-max-${SERVER_VERSION}.tgz`);
    const printed = clientConfiguration("/p", "/x/dist/index.js").join("\n");
    expect(printed).toContain("Sessions start with the minimal profile (the core, scene, script and editor toolsets)");
    expect(printed).toContain("find_tools");
    expect(printed).toContain("2d, 3d, ci or full");
  });
});

/** An executable that prints a Godot version for --version. */
function fakeGodot(version: string): string {
  const dir = tempDir();
  const file = path.join(dir, "godot");
  fs.writeFileSync(file, `#!/bin/sh\necho "${version}"\n`, { mode: 0o755 });
  return file;
}

function byName(checks: Check[]): Record<string, Check> {
  return Object.fromEntries(checks.map((c) => [c.name, c]));
}

describe("doctor failures (no editor)", () => {
  const env = { HOME: os.tmpdir(), PATH: "/nonexistent" };

  it("an old Node, an old Godot, a missing addon and a disabled plugin each fail with what to do", async () => {
    const dir = project();
    const { checks, exitCode } = await runDoctor(
      { project: dir, godot: fakeGodot("4.4.1.stable.official.abc") },
      { env, cwd: dir, nodeVersion: "20.11.0", editorTimeoutMs: 500 },
    );
    const c = byName(checks);
    expect(exitCode).toBe(1);
    expect(c.node).toMatchObject({ status: "fail", fix: expect.stringContaining("22") });
    expect(c.server).toMatchObject({ status: "ok", message: expect.stringContaining("sessions start with the minimal profile (the default;") });
    expect(c.godot).toMatchObject({ status: "fail", message: expect.stringContaining("older than 4.5") });
    expect(c.addon).toMatchObject({ status: "fail", fix: expect.stringContaining("godot-mcp-max install") });
    expect(c.plugin).toMatchObject({ status: "fail" });
    expect(c.bridge).toMatchObject({ status: "warn" });
    expect(c.gut).toMatchObject({ status: "warn" });
    expect(c.editor).toMatchObject({ status: "warn", message: expect.stringContaining("no endpoint file") });
  });

  it("an addon of another version fails, a stale endpoint file warns, a missing Godot fails", async () => {
    const dir = project();
    install({ project: dir, force: false, enable: true }, { listing: "" });
    fs.writeFileSync(
      path.join(dir, "addons", "godot_mcp_max", "plugin.cfg"),
      fs.readFileSync(path.join(dir, "addons", "godot_mcp_max", "plugin.cfg"), "utf8").replace(SERVER_VERSION, "0.0.1"),
    );
    fs.mkdirSync(path.join(dir, ".godot", "mcp_max"), { recursive: true });
    fs.writeFileSync(path.join(dir, ".godot", "mcp_max", "endpoint.json"), JSON.stringify({ port: 1, pid: 999999, token: "x" }));
    const { checks, exitCode } = await runDoctor(
      { project: dir, godot: path.join(dir, "no-godot-here") },
      { env, cwd: dir, nodeVersion: "26.0.0", editorTimeoutMs: 500 },
    );
    const c = byName(checks);
    expect(exitCode).toBe(1);
    expect(c.node!.status).toBe("ok");
    expect(c.godot).toMatchObject({ status: "fail", message: expect.stringContaining("not an executable file") });
    expect(c.addon).toMatchObject({ status: "fail", message: expect.stringContaining("0.0.1") });
    expect(c.plugin!.status).toBe("ok");
    expect(c.bridge!.status).toBe("ok");
    expect(c.editor).toMatchObject({ status: "warn", message: expect.stringContaining("999999") });
  });

  it("the server line names the profile from the environment, and fails on one the server would refuse", async () => {
    const dir = project();
    const run = async (extra: Record<string, string>): Promise<Check> =>
      byName((await runDoctor({ project: dir, godot: fakeGodot("4.7.2.stable.official.abc") }, { env: { ...env, ...extra }, cwd: dir, nodeVersion: "26.0.0", editorTimeoutMs: 200 })).checks).server!;
    expect((await run({ GODOT_MCP_MAX_PROFILE: "2d" })).message).toContain("the 2d profile (GODOT_MCP_MAX_PROFILE)");
    expect((await run({ GODOT_MCP_MAX_TOOLSETS: "core,vfx" })).message).toContain("the toolsets core, vfx (GODOT_MCP_MAX_TOOLSETS)");
    expect(await run({ GODOT_MCP_MAX_PROFILE: "tiny" })).toMatchObject({ status: "fail", message: expect.stringContaining("Unknown profile") });
  });

  it("a --project that is not a project fails; none found from the working directory only warns", async () => {
    const dir = tempDir();
    const explicit = await runDoctor({ project: dir, godot: fakeGodot("4.7.2.stable.official.abc") }, { env, cwd: dir, nodeVersion: "26.0.0" });
    expect(byName(explicit.checks).project!.status).toBe("fail");
    expect(explicit.exitCode).toBe(1);
    const found = await runDoctor({ godot: fakeGodot("4.7.2.stable.official.abc") }, { env, cwd: dir, nodeVersion: "26.0.0" });
    expect(byName(found.checks).project!.status).toBe("warn");
    expect(byName(found.checks).godot!.status).toBe("ok");
    expect(byName(found.checks).templates!.status).toBe("warn");
    expect(found.exitCode).toBe(0);
  });
});
