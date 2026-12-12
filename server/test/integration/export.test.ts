import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { endpointPath } from "../../src/bridge/discovery.js";
import { listPackFiles } from "../../src/headless/pack-files.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, removeTestProject, runGodot, startEditor, testHome, type GodotEditor } from "../helpers/godot.js";
import { addHeadlessFixture, expectNoRunsLeft, HeadlessSession, write } from "../helpers/headless-tools.js";
import { recordProject } from "../helpers/pid-registry.js";
import { TEMP_PREFIX } from "../helpers/paths.js";

/**
 * The export toolset with no editor: presets read from the file, pack and
 * patch exports really run (no templates needed) and are checked by running
 * the game from them, release exports refused without templates, and the
 * credentials mask. Then one pack export beside a connected editor.
 */

const SECRET_KEY = "m8secretkey0123456789abcdef0123456789abcdef0123456789abcdef0123";
const SECRET_PASSWORD = "m8-keystore-password";

const PRESETS = `[preset.0]

name="Linux"
platform="Linux"
runnable=true
advanced_options=false
dedicated_server=false
custom_features=""
export_filter="all_resources"
include_filter="data/*.json"
exclude_filter=""
export_path="build/game.x86_64"
patches=PackedStringArray()
encryption_include_filters=""
encryption_exclude_filters=""
seed=0
encrypt_pck=false
encrypt_directory=false
script_export_mode=2

[preset.0.options]

custom_template/debug=""
custom_template/release=""
debug/export_console_wrapper=1
binary_format/embed_pck=false
binary_format/architecture="x86_64"

[preset.1]

name="No path"
platform="Windows Desktop"
runnable=false
dedicated_server=false
custom_features="demo, \\"quoted\\""
export_filter="all_resources"
include_filter=""
exclude_filter="*.txt"
export_path=""

[preset.1.options]

binary_format/architecture="arm64"

[preset.2]

name="Android"
platform="Android"
runnable=false
dedicated_server=false
custom_features=""
export_filter="all_resources"
include_filter=""
exclude_filter=""
export_path="build/game.apk"

[preset.2.options]

gradle_build/use_gradle_build=false
keystore/release="res://missing.keystore"
package/unique_name="org.example.m8"
`;

const CREDENTIALS = `[preset.0]

script_encryption_key="${SECRET_KEY}"

[preset.2.options]

keystore/release_user="m8-user"
keystore/release_password="${SECRET_PASSWORD}"
keystore/debug_password=""
`;

interface ExportResult {
  exit_code: number | null;
  timed_out: boolean;
  command: string[];
  output: { stdout: string; stderr: string; truncated: boolean; path: string; res_path?: string; exists: boolean; size_bytes: number; files: string[] };
  errors: Array<{ severity: string; message: string }>;
  success: boolean;
  preset: string;
  mode?: string;
  files_in_pack?: number;
  files_in_patch?: string[];
  base_packs?: string[];
  editor: { connected: boolean; rescanned: boolean };
}

function scratchDir(): string {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
  recordProject(dir);
  return dir;
}

describe("export tools with no editor", () => {
  let project: string;
  let session: HeadlessSession;
  const scratch: string[] = [];

  beforeAll(async () => {
    project = await createTestProject({
      mutate: (dir) => {
        addHeadlessFixture(dir);
        write(dir, "export_presets.cfg", PRESETS);
      },
    });
    write(project, ".godot/export_credentials.cfg", CREDENTIALS);
    session = await HeadlessSession.start(project);
  });

  afterAll(async () => {
    await session?.close();
    for (const dir of scratch) removeTestProject(dir);
    if (project) {
      await expectNoRunsLeft(project);
      expect(fs.existsSync(endpointPath(project))).toBe(false);
      removeTestProject(project);
    }
    assertNoEditorsLeft();
  });

  it("list_export_presets reads every preset from the file, with problems and templates_installed", async () => {
    const listed = await session.ok<{ presets: Array<Record<string, unknown>>; total: number; file_exists: boolean }>("list_export_presets");
    expect(listed.total).toBe(3);
    expect(listed.file_exists).toBe(true);
    expect(listed.presets[0]).toEqual({
      index: 0,
      name: "Linux",
      platform: "Linux",
      runnable: true,
      export_path: "build/game.x86_64",
      export_filter: "all_resources",
      include_filter: "data/*.json",
      exclude_filter: "",
      custom_features: "",
      dedicated_server: false,
      templates_installed: false,
      problems: [
        expect.stringContaining("Export templates for release are missing"),
        expect.stringContaining("Export templates for debug are missing"),
      ],
    });
    expect(listed.presets[1]).toMatchObject({ name: "No path", platform: "Windows Desktop", custom_features: 'demo, "quoted"', export_path: "" });
    expect(listed.presets[1]?.problems).toEqual(expect.arrayContaining([expect.stringContaining("export_path is empty")]));
    expect(listed.presets[2]?.problems).toEqual(expect.arrayContaining([expect.stringContaining("res://missing.keystore does not exist")]));
    expect(JSON.stringify(listed)).not.toContain(SECRET_PASSWORD);
  });

  it("get_export_info masks credentials: values from export_credentials.cfg are never returned", async () => {
    const info = await session.ok<{
      godot: { version: string };
      templates: { installed: boolean; path: string; version_needed: string };
      presets: number;
      preset: { name: string; values: Record<string, unknown>; options: Record<string, unknown>; files: { count: number; by_type: Record<string, { count: number }> }; ready: boolean; blockers: string[] };
    }>("get_export_info", { preset: "Android" });
    expect(info.presets).toBe(3);
    expect(info.templates.installed).toBe(false);
    expect(info.templates.path.startsWith(testHome())).toBe(true);
    expect(info.templates.version_needed).toMatch(/^4\.\d+(\.\d+)?\.\w+$/);
    expect(info.preset.options).toMatchObject({
      // Godot keeps keystore paths with the credentials too.
      "keystore/release": { set: true },
      "keystore/release_user": { set: true },
      "keystore/release_password": { set: true },
      "keystore/debug_password": { set: false },
      "package/unique_name": "org.example.m8",
    });
    expect(info.preset.ready).toBe(false);
    expect(info.preset.blockers).toEqual(expect.arrayContaining([expect.stringContaining("android_release.apk"), expect.stringContaining("missing.keystore")]));
    expect(info.preset.files.count).toBeGreaterThan(0);
    expect(info.preset.files.by_type.tscn?.count).toBeGreaterThan(0);
    const linux = await session.ok<{ preset: { values: Record<string, unknown> } }>("get_export_info", { preset: 0 });
    expect(linux.preset.values.script_encryption_key).toEqual({ set: true });
    const text = JSON.stringify([info, linux]);
    for (const secret of [SECRET_KEY, SECRET_PASSWORD, "m8-user"]) expect(text).not.toContain(secret);
    expect((await session.fail("get_export_info", { preset: "Nope" })).code).toBe("not_found");
  });

  it("export_project pack: writes a .pck the game runs from, and refuses to overwrite it", async () => {
    const result = await session.ok<ExportResult>("export_project", { preset: "Linux", mode: "pack", path: "res://build/v1.pck" });
    expect(result.success).toBe(true);
    expect(result.exit_code).toBe(0);
    expect(result.mode).toBe("pack");
    expect(result.command).toEqual(expect.arrayContaining(["--headless", "--path", project, "--export-pack", "Linux", path.join(project, "build", "v1.pck")]));
    expect(result.command).not.toContain("--editor");
    expect(result.output).toMatchObject({ path: path.join(project, "build", "v1.pck"), res_path: "res://build/v1.pck", exists: true });
    expect(result.output.size_bytes).toBeGreaterThan(1000);
    expect(result.output.files).toEqual([path.join(project, "build", "v1.pck")]);
    const listing = listPackFiles(path.join(project, "build", "v1.pck"));
    expect(result.files_in_pack).toBe(listing.files.length);
    expect(listing.files).toContain("res://project.binary");
    expect(listing.files.some((f) => f.startsWith("res://headless/quits.tscn"))).toBe(true);
    expect(result.editor).toEqual({ connected: false, rescanned: false });

    // The game runs from the pack, outside the project.
    const cwd = scratchDir();
    scratch.push(cwd);
    const run = await runGodot(["--headless", "--main-pack", path.join(project, "build", "v1.pck"), "res://headless/quits.tscn"], { projectDir: cwd, cwd });
    expect(run.code).toBe(7);
    expect(run.output).toContain("quits: done");

    const again = await session.fail("export_project", { preset: "Linux", mode: "pack", path: "res://build/v1.pck" });
    expect(again.code).toBe("already_exists");
    const replaced = await session.ok<ExportResult>("export_project", { preset: 0, mode: "pack", path: "res://build/v1.pck", overwrite: true });
    expect(replaced.success).toBe(true);
  });

  it("export_patch_pck: a patch with only the changed script, which the game loads over the base pack", async () => {
    const base = path.join(project, "build", "base.pck");
    expect((await session.ok<ExportResult>("export_project", { preset: "Linux", mode: "pack", path: base })).success).toBe(true);
    const script = path.join(project, "headless", "quits.gd");
    fs.writeFileSync(script, fs.readFileSync(script, "utf8").replace('print("quits: done")', 'print("quits: patched")'));
    const result = await session.ok<ExportResult>("export_patch_pck", { preset: "Linux", path: "res://build/patch1.pck", base_packs: ["res://build/base.pck"] });
    expect(result.success).toBe(true);
    expect(result.base_packs).toEqual([base]);
    expect(result.command).toEqual(expect.arrayContaining(["--export-patch", "Linux", path.join(project, "build", "patch1.pck"), "--patches", base]));
    expect(result.files_in_patch?.length).toBeGreaterThanOrEqual(1);
    expect(result.files_in_patch?.every((f) => f.startsWith("res://headless/quits.gd"))).toBe(true);

    const cwd = scratchDir();
    scratch.push(cwd);
    fs.writeFileSync(
      path.join(cwd, "load_patch.gd"),
      `extends SceneTree\n\nfunc _initialize() -> void:\n\tprint("patch loaded: ", ProjectSettings.load_resource_pack(OS.get_cmdline_user_args()[0]))\n\tchange_scene_to_file("res://headless/quits.tscn")\n`,
    );
    const run = await runGodot(
      ["--headless", "--main-pack", base, "-s", path.join(cwd, "load_patch.gd"), "--", path.join(project, "build", "patch1.pck")],
      { projectDir: cwd, cwd },
    );
    expect(run.output).toContain("patch loaded: true");
    expect(run.output).toContain("quits: patched");
    expect(run.code).toBe(7);

    expect((await session.fail("export_patch_pck", { preset: "Linux", path: "res://build/patch2.pck", base_packs: ["res://build/none.pck"] })).code).toBe("not_found");
    expect((await session.fail("export_patch_pck", { preset: "Linux", path: "res://build/patch2.pck" })).code).toBe("invalid_params");
    expect((await session.fail("export_patch_pck", { preset: "Linux", path: "res://build/patch1.pck", base_packs: [base] })).code).toBe("already_exists");
  });

  it("export_project release and debug are refused before starting when the templates are missing", async () => {
    for (const mode of ["release", "debug"]) {
      const error = await session.fail("export_project", { preset: "Linux", mode });
      expect(error.code).toBe("templates_missing");
      expect(error.message).toContain(`linux_${mode}.x86_64`);
      expect(error.hint).toContain("Manage Export Templates");
      expect(error.hint).toContain('mode "pack"');
      expect(error.data?.templates_dir).toEqual(expect.stringContaining(testHome()));
    }
    expect(fs.existsSync(path.join(project, "build", "game.x86_64"))).toBe(false);
  });

  it("a preset without a path, a pack path that is not .pck or .zip, and an output Godot cannot write", async () => {
    expect((await session.fail("export_project", { preset: "No path", mode: "pack" })).code).toBe("invalid_params");
    expect((await session.fail("export_project", { preset: "Linux", mode: "pack", path: "res://build/x.txt" })).code).toBe("invalid_params");
    expect((await session.fail("export_project", { preset: "Missing", mode: "pack" })).code).toBe("not_found");
    // A folder where the file should go: Godot fails, and the result says so.
    fs.mkdirSync(path.join(project, "build", "folder.pck"), { recursive: true });
    const result = await session.ok<ExportResult>("export_project", { preset: "Linux", mode: "pack", path: "res://build/folder.pck", overwrite: true });
    expect(result.success).toBe(false);
    expect(result.exit_code).not.toBe(0);
    expect(result.errors.some((e) => e.severity === "error" && /Save PCK|export/i.test(e.message))).toBe(true);
  });

  it("a fresh checkout (no .godot folder) exports a working pack: Godot imports first by itself", async () => {
    const fresh = await createTestProject({ mutate: (dir) => { addHeadlessFixture(dir); write(dir, "export_presets.cfg", PRESETS); } });
    try {
      fs.rmSync(path.join(fresh, ".godot"), { recursive: true, force: true });
      const own = await HeadlessSession.start(fresh);
      try {
        const result = await own.ok<ExportResult>("export_project", { preset: "Linux", mode: "pack", path: "res://build/fresh.pck" });
        expect(result.success).toBe(true);
        expect(fs.existsSync(path.join(fresh, ".godot", "imported"))).toBe(true);
        const cwd = scratchDir();
        scratch.push(cwd);
        const run = await runGodot(["--headless", "--main-pack", path.join(fresh, "build", "fresh.pck"), "res://headless/quits.tscn"], { projectDir: cwd, cwd });
        expect(run.code).toBe(7);
      } finally {
        await own.close();
      }
    } finally {
      await expectNoRunsLeft(fresh);
      removeTestProject(fresh);
    }
  });

  const templates = process.env.GODOT_MCP_MAX_EXPORT_TEMPLATES;
  it.skipIf(!templates)("with export templates (GODOT_MCP_MAX_EXPORT_TEMPLATES), a release export writes a real binary", async () => {
    const exe = await session.ok<{ export_templates: { path: string } }>("get_godot_executable");
    fs.mkdirSync(path.dirname(exe.export_templates.path), { recursive: true });
    if (!fs.existsSync(exe.export_templates.path)) fs.symlinkSync(templates as string, exe.export_templates.path);
    const result = await session.ok<ExportResult>("export_project", { preset: "Linux", path: "res://build/real/game.x86_64" });
    expect(result.success).toBe(true);
    expect(result.output.size_bytes).toBeGreaterThan(1_000_000);
  });
});

describe("export beside a connected editor", () => {
  let editor: GodotEditor;
  let session: HeadlessSession;

  beforeAll(async () => {
    const project = await createTestProject({
      mutate: (dir) => {
        addHeadlessFixture(dir);
        write(dir, "export_presets.cfg", PRESETS);
      },
    });
    editor = await startEditor({ projectDir: project, removeProjectOnStop: true });
    session = await HeadlessSession.start(project);
  });

  afterAll(async () => {
    await session?.close();
    if (editor) {
      try {
        if (editor.running && editor.endpoint) await expectNoUnexpectedErrors(editor.endpoint);
      } finally {
        await expectNoRunsLeft(editor.projectDir).catch(() => {});
        await editor.stop();
      }
    }
    assertNoEditorsLeft();
  });

  it("a pack export into the project leaves the endpoint file alone and asks the editor to rescan", async () => {
    await session.ok("get_project_info");
    const file = endpointPath(editor.projectDir);
    const before = fs.readFileSync(file, "utf8");
    const mtime = fs.statSync(file).mtimeMs;
    const result = await session.ok<ExportResult>("export_project", { preset: "Linux", mode: "pack", path: "res://build/beside.pck" });
    expect(result.success).toBe(true);
    expect(result.editor).toEqual({ connected: true, rescanned: true });
    expect(fs.readFileSync(file, "utf8")).toBe(before);
    expect(fs.statSync(file).mtimeMs).toBe(mtime);
    expect(editor.running).toBe(true);
    expect(await session.ok("get_project_info")).toMatchObject({ project_path: editor.projectDir });
  });
});
