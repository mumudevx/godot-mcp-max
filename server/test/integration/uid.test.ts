import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ToolSession, TRAVERSAL_PATHS } from "../helpers/project-tools.js";

/** UIDs fixed in the fixture: in the scene and resource headers, and in committed .uid files. */
const FIXED: Array<[string, string]> = [
  ["uid://b8mcpmaxmain1", "res://main.tscn"],
  ["uid://c1mcpmaxlvl1", "res://scenes/level_one.tscn"],
  ["uid://d2mcpmaxhud1", "res://scenes/ui/hud.tscn"],
  ["uid://e3mcpmaxred1", "res://resources/materials/red.tres"],
  ["uid://b1mcpmaxgame", "res://game.gd"],
  ["uid://b2mcpmaxsett", "res://settings.gd"],
  ["uid://b3mcpmaxplyr", "res://scripts/player.gd"],
  ["uid://b4mcpmaxenmy", "res://scripts/enemy_ai.gd"],
  ["uid://b5mcpmaxwatr", "res://shaders/water.gdshader"],
];

let session: ToolSession;
let iconUid: string;

beforeAll(async () => {
  session = await ToolSession.start();
  // The import step wrote this UID into icon.svg.import; it is random per copy.
  const importFile = fs.readFileSync(path.join(session.projectDir, "icon.svg.import"), "utf8");
  iconUid = /^uid="(uid:\/\/[a-z0-9]+)"$/m.exec(importFile)?.[1] as string;
  expect(iconUid).toMatch(/^uid:\/\/[a-z0-9]+$/);
});

afterAll(async () => {
  await session?.stop();
});

describe("uid_to_project_path", () => {
  it("resolves every fixed UID of the fixture and the generated one of an imported file", async () => {
    for (const [uid, p] of FIXED) {
      expect(await session.ok("uid_to_project_path", { uid })).toEqual({ uid, path: p });
    }
    expect(await session.ok("uid_to_project_path", { uid: iconUid })).toEqual({ uid: iconUid, path: "res://icon.svg" });
  });

  it("a malformed UID is invalid_params", async () => {
    for (const uid of ["uid://ABC", "uid://", "b8mcpmaxmain1", "res://main.tscn", "uid://b8-mcp", "uid://<invalid>", "uid://zzzzzzzzzzzzzz"]) {
      const error = await session.fail("uid_to_project_path", { uid });
      expect(error.code, uid).toBe("invalid_params");
      expect(error.hint, uid).toContain("uid://");
    }
    for (const params of [{}, { uid: "" }, { uid: 5 }]) {
      expect((await session.fail("uid_to_project_path", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });

  it("a well-formed UID that no file has is not_found", async () => {
    const error = await session.fail("uid_to_project_path", { uid: "uid://b9nosuchfile" });
    expect(error.code).toBe("not_found");
    expect(error.data).toEqual({ uid: "uid://b9nosuchfile" });
  });
});

describe("project_path_to_uid", () => {
  it("returns the UID of every fixture file that has one, by res:// or relative path", async () => {
    for (const [uid, p] of FIXED) {
      expect(await session.ok("project_path_to_uid", { path: p })).toEqual({ path: p, uid });
    }
    expect(await session.ok("project_path_to_uid", { path: "res://icon.svg" })).toEqual({ path: "res://icon.svg", uid: iconUid });
    expect(await session.ok("project_path_to_uid", { path: "scripts/player.gd" })).toEqual({ path: "res://scripts/player.gd", uid: "uid://b3mcpmaxplyr" });
    expect(await session.ok("project_path_to_uid", { path: "res://scenes/./ui//hud.tscn" })).toEqual({
      path: "res://scenes/ui/hud.tscn",
      uid: "uid://d2mcpmaxhud1",
    });
  });

  it("files without a UID give uid null and a reason", async () => {
    for (const p of ["res://docs/notes.txt", "res://data/config.json", "res://project.godot", "res://.hidden_stuff/secret.txt", "res://data/ümlaut_名前.txt", "res://data/file with spaces.txt"]) {
      const result = await session.ok<{ path: string; uid: unknown; reason: string }>("project_path_to_uid", { path: p });
      expect(result.path, p).toBe(p);
      expect(result.uid, p).toBeNull();
      expect(result.reason, p).toMatch(/no UID/);
    }
  });

  it("a folder is invalid_params; a missing file is not_found with suggestions", async () => {
    expect((await session.fail("project_path_to_uid", { path: "res://scenes" })).code).toBe("invalid_params");
    expect((await session.fail("project_path_to_uid", { path: "res://" })).code).toBe("invalid_params");
    const missing = await session.fail("project_path_to_uid", { path: "res://scripts/playr.gd" });
    expect(missing.code).toBe("not_found");
    expect(missing.data).toEqual({ path: "res://scripts/playr.gd", suggestions: ["res://scripts/player.gd", "res://scripts/enemy_ai.gd"] });
    const deep = await session.fail("project_path_to_uid", { path: "res://nowhere/at/all.gd" });
    expect(deep.code).toBe("not_found");
    expect(deep.data?.path).toBe("res://nowhere/at/all.gd");
  });

  it("refuses paths outside res:// and bad parameters", async () => {
    for (const p of TRAVERSAL_PATHS) {
      expect((await session.fail("project_path_to_uid", { path: p })).code, p).toBe("invalid_params");
    }
    for (const params of [{}, { path: "" }, { path: 3 }]) {
      expect((await session.fail("project_path_to_uid", params)).code, JSON.stringify(params)).toBe("invalid_params");
    }
  });

  it("waits for a running file system scan", async () => {
    expect((await session.ok<{ scanning: boolean }>("internal.rescan")).scanning).toBe(true);
    expect(await session.ok("project_path_to_uid", { path: "res://scripts/player.gd" })).toEqual({ path: "res://scripts/player.gd", uid: "uid://b3mcpmaxplyr" });
    expect((await session.ok<{ scanning: boolean }>("internal.rescan")).scanning).toBe(true);
    expect(await session.ok("uid_to_project_path", { uid: "uid://b8mcpmaxmain1" })).toEqual({ uid: "uid://b8mcpmaxmain1", path: "res://main.tscn" });
  });
});
