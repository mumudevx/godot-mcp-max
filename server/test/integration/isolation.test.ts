import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { removeTestProject, runGodot, testHome } from "../helpers/godot.js";
import { TEMP_PREFIX } from "../helpers/paths.js";

// Every Godot process the helpers start runs with HOME (and the variables
// Godot prefers over it) pointing at a temp folder of the test run, so the
// developer's editor settings, caches and app_userdata are never touched.

const inside = (file: string, dir: string): boolean => {
  const relative = path.relative(fs.realpathSync(dir), file);
  return relative !== "" && !relative.startsWith("..") && !path.isAbsolute(relative);
};

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

describe("test isolation", () => {
  it("the test home is a temp folder, not the developer's home", () => {
    const home = testHome();
    expect(inside(home, os.tmpdir())).toBe(true);
    expect(home).not.toBe(os.homedir());
  });

  it("a test editor keeps its editor settings, caches and user data inside the test home", async () => {
    const home = testHome();
    const paths = await session.ok<Record<string, string>>("internal.editor_paths");
    for (const key of ["config_dir", "data_dir", "cache_dir", "user_data_dir", "os_config_dir", "os_data_dir", "os_cache_dir"]) {
      const value = paths[key] as string;
      expect(inside(value, home), `${key} = ${value} should be inside ${home}`).toBe(true);
      expect(value.startsWith(path.join(os.homedir(), "Library")), `${key} = ${value}`).toBe(false);
    }
    // The settings file the editor actually wrote is the one in the test home.
    const settings = fs.readdirSync(paths.config_dir as string).filter((name) => /^editor_settings-.*\.tres$/.test(name));
    expect(settings.length).toBe(1);
  });

  it("processes run to completion (imports, scripts) get the test home too", async () => {
    const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
    try {
      fs.writeFileSync(path.join(dir, "project.godot"), 'config_version=5\n\n[application]\n\nconfig/name="Isolation Probe"\n');
      fs.writeFileSync(
        path.join(dir, "probe.gd"),
        'extends SceneTree\n\n\nfunc _init() -> void:\n\tprint("CONFIG=" + OS.get_config_dir())\n\tprint("USER=" + OS.get_user_data_dir())\n\tquit()\n',
      );
      const result = await runGodot(["--headless", "--path", dir, "--script", "res://probe.gd"], { projectDir: dir });
      expect(result.code, result.output).toBe(0);
      const config = /CONFIG=(.*)/.exec(result.output)?.[1]?.trim() ?? "";
      const user = /USER=(.*)/.exec(result.output)?.[1]?.trim() ?? "";
      expect(inside(config, testHome()), config).toBe(true);
      expect(inside(user, testHome()), user).toBe(true);
    } finally {
      removeTestProject(dir);
    }
  });
});
