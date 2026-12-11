import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { solidPng, triangleGlb } from "../helpers/asset-files.js";
import { TRAVERSAL_PATHS, type ToolSession } from "../helpers/project-tools.js";
import { startResourceSession, type ReadResource } from "../helpers/resource-tools.js";

interface ImportState {
  path: string;
  state: "imported" | "failed" | "pending" | "not_found" | "not_importable";
  type?: string;
  error?: string;
}

interface Waited {
  done: boolean;
  files: ImportState[];
  waited_ms: number;
}

/** What the engine logs when it imports the broken PNG. */
const IMPORT_ERRORS = [/broken\.png/, /Not a PNG file/, /Error importing/, /Error loading image/, /ERR_FILE_CORRUPT/];

describe("wait_for_import", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startResourceSession();
  });

  afterAll(async () => {
    await session?.stop(IMPORT_ERRORS);
  });

  const write = (rel: string, bytes: Buffer | string): void => {
    const file = path.join(session.projectDir, rel);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, bytes);
  };

  it("waits for a PNG, a GLB and a broken file copied in from outside, and reports each", async () => {
    write("incoming/red.png", solidPng(8, 4, [255, 0, 0]));
    write("incoming/triangle.glb", triangleGlb());
    write("incoming/broken.png", "this is not a png at all");
    const waited = await session.ok<Waited>("wait_for_import", {
      paths: ["res://incoming/red.png", "res://incoming/triangle.glb", "res://incoming/broken.png", "res://incoming/none.png", "res://resource_fixture/red.tres"],
    });
    expect(waited.done).toBe(true);
    const byPath = Object.fromEntries(waited.files.map((f) => [f.path, f]));
    expect(byPath["res://incoming/red.png"]).toEqual({ path: "res://incoming/red.png", state: "imported", type: "CompressedTexture2D" });
    expect(byPath["res://incoming/triangle.glb"]).toEqual({ path: "res://incoming/triangle.glb", state: "imported", type: "PackedScene" });
    expect(byPath["res://incoming/broken.png"]).toMatchObject({ state: "failed" });
    expect(byPath["res://incoming/broken.png"]?.error).toContain("broken.png");
    expect(byPath["res://incoming/none.png"]).toEqual({ path: "res://incoming/none.png", state: "not_found" });
    expect(byPath["res://resource_fixture/red.tres"]).toEqual({ path: "res://resource_fixture/red.tres", state: "not_importable", type: "StandardMaterial3D" });

    const texture = await session.ok<ReadResource>("read_resource", { path: "res://incoming/red.png", names: ["resource_name"] });
    expect(texture).toMatchObject({ type: "CompressedTexture2D", imported: true });
    const width = await session.ok<{ returned: [number, number, string] }>("execute_editor_script", {
      code: 'var t: Texture2D = load("res://incoming/red.png")\nvar s: PackedScene = load("res://incoming/triangle.glb")\nvar root: Node = s.instantiate()\nvar mesh: MeshInstance3D = root.find_child("Triangle", true, false) as MeshInstance3D\nvar result: Array = [t.get_width(), t.get_height(), mesh.mesh.get_class() if mesh != null else ""]\nroot.free()\nreturn result',
    });
    expect(width.returned).toEqual([8, 4, "ArrayMesh"]);
  });

  it("without paths reports what it imported during the wait, and a timeout is a normal result", async () => {
    write("incoming/second/blue.png", solidPng(2, 2, [0, 0, 255]));
    const waited = await session.ok<Waited>("wait_for_import", {});
    expect(waited.done).toBe(true);
    expect(waited.files).toContainEqual({ path: "res://incoming/second/blue.png", state: "imported", type: "CompressedTexture2D" });
    const idle = await session.ok<Waited>("wait_for_import", { rescan: false });
    expect(idle).toMatchObject({ done: true, files: [] });
    write("incoming/third/green.png", solidPng(2, 2, [0, 255, 0]));
    const quick = await session.ok<Waited>("wait_for_import", { paths: ["res://incoming/third/green.png"], rescan: false, timeout_ms: 0 });
    expect(quick.done).toBe(false);
    expect(quick.files).toEqual([{ path: "res://incoming/third/green.png", state: "pending" }]);
    const later = await session.ok<Waited>("wait_for_import", { paths: ["res://incoming/third/green.png"] });
    expect(later).toMatchObject({ done: true, files: [{ state: "imported" }] });
  });

  it("refuses bad arguments", async () => {
    for (const bad of TRAVERSAL_PATHS) expect((await session.fail("wait_for_import", { paths: [bad] })).code, bad).toBe("invalid_params");
    expect((await session.fail("wait_for_import", { timeout_ms: 400_000 })).code).toBe("invalid_params");
    expect((await session.fail("wait_for_import", { paths: "res://a.png" })).code).toBe("invalid_params");
  });
});
