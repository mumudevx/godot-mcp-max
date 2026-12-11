import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start();
});

afterAll(async () => {
  await session?.stop();
});

const writable = async (path: string): Promise<string> => (await session.ok<{ path: string }>("internal.check_writable", { path })).path;

async function refused(path: string, pattern: RegExp): Promise<void> {
  const err = await session.fail("internal.check_writable", { path });
  expect(err.code, path).toBe("invalid_params");
  expect(`${err.message} ${err.hint ?? ""}`, path).toMatch(pattern);
}

describe("write-target policy (Paths.check_writable)", () => {
  it("accepts paths under res://, existing or not, and returns them normalised", async () => {
    expect(await writable("res://scripts/new.gd")).toBe("res://scripts/new.gd");
    expect(await writable("scenes/new.tscn")).toBe("res://scenes/new.tscn");
    expect(await writable("res://new_folder/deeper/thing.tres")).toBe("res://new_folder/deeper/thing.tres");
    expect(await writable("res://scripts/./a/../player.gd")).toBe("res://scripts/player.gd");
    expect(await writable("res://project.godot")).toBe("res://project.godot");
    // Names that only start like the protected folders are fine.
    expect(await writable("res://addons/other_plugin/x.gd")).toBe("res://addons/other_plugin/x.gd");
    expect(await writable("res://addons/godot_mcp_max_extra/x.gd")).toBe("res://addons/godot_mcp_max_extra/x.gd");
    expect(await writable("res://.godot_backup/x.txt")).toBe("res://.godot_backup/x.txt");
    // The .gdignore folder itself is not inside itself.
    expect(await writable("res://ignored_assets")).toBe("res://ignored_assets");
  });

  it("refuses paths outside res:// and the project folder itself", async () => {
    for (const p of TRAVERSAL_PATHS) await refused(p, /res:\/\/|outside|leaves|Absolute/);
    await refused("res://", /The project folder itself cannot be written to/);
    await refused("", /The project folder itself cannot be written to/);
  });

  it("refuses .godot/, compared case-insensitively", async () => {
    await refused("res://.godot/imported/x.ctex", /inside \.godot\/, the editor's cache and import folder/);
    await refused("res://.godot", /inside \.godot\//);
    await refused(".godot/editor/x.cfg", /inside \.godot\//);
    await refused("res://.GODOT/x.cfg", /inside \.godot\//);
  });

  it("refuses this plugin's folder, compared case-insensitively", async () => {
    await refused("res://addons/godot_mcp_max/plugin.gd", /inside the godot-mcp-max plugin folder/);
    await refused("res://addons/godot_mcp_max", /inside the godot-mcp-max plugin folder/);
    await refused("addons/godot_mcp_max/core/new.gd", /Tools may not change the plugin that runs them/);
    await refused("res://Addons/Godot_MCP_Max/x.gd", /inside the godot-mcp-max plugin folder/);
  });

  it("refuses anything inside a folder that contains .gdignore", async () => {
    await refused("res://ignored_assets/raw.txt", /inside res:\/\/ignored_assets, which contains a \.gdignore file/);
    await refused("res://ignored_assets/sub/new.txt", /inside res:\/\/ignored_assets, which contains a \.gdignore file/);
    await refused("res://ignored_assets/sub/deeper/new.txt", /Godot does not import anything below a folder with \.gdignore/);
  });
});
