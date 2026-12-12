import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { fixture, SCRIPT_FIXTURE_ERRORS, startScriptSession } from "../helpers/script-tools.js";
import { slowLimit } from "../helpers/slow.js";

interface Member {
  name: string;
  signature?: string;
  flags?: string[];
  type?: string;
  default?: string;
  value?: unknown;
  values?: Record<string, number>;
  data_type?: string;
  description?: string;
  class?: string;
  exported?: boolean;
  return?: string;
}

interface Reference {
  class: string;
  kind: "engine" | "builtin" | "script";
  path?: string;
  inherits: string[];
  brief?: string;
  description?: string;
  descriptions: boolean;
  methods?: Member[];
  properties?: Member[];
  signals?: Member[];
  constants?: Member[];
  enums?: Member[];
  theme_items?: Member[];
  totals: Record<string, number>;
  truncated: boolean;
  godot_version: string;
}

const byName = (items: Member[] | undefined, name: string): Member => {
  const found = items?.find((m) => m.name === name);
  expect(found, `no member ${name} in ${items?.map((m) => m.name).join(", ")}`).toBeDefined();
  return found as Member;
};

describe("get_class_reference", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession();
  });

  afterAll(async () => {
    await session?.stop(SCRIPT_FIXTURE_ERRORS);
  });

  it("describes an engine class with the descriptions of the editor's Godot version", async () => {
    const info = await session.ok<{ godot_version: { string: string } }>("get_project_info");
    const ref = await session.ok<Reference>("get_class_reference", { class: "Node2D", limit: 1000 });
    // When the dump failed, the result says why (descriptions_unavailable).
    expect(ref, String((ref as { descriptions_unavailable?: unknown }).descriptions_unavailable)).toMatchObject({ class: "Node2D", kind: "engine", inherits: ["CanvasItem", "Node", "Object"], descriptions: true, truncated: false });
    expect(ref.godot_version).toBe(info.godot_version.string);
    expect(ref.brief).toMatch(/2D game object/);
    expect(ref.description).toMatch(/transform/);
    expect(byName(ref.methods, "rotate")).toEqual({
      name: "rotate",
      signature: "rotate(radians: float) -> void",
      return: "void",
      flags: [],
      description: expect.stringMatching(/rotation/i),
    });
    expect(byName(ref.methods, "to_local")).toMatchObject({ signature: "to_local(global_point: Vector2) -> Vector2", flags: ["const"] });
    expect(byName(ref.properties, "position")).toMatchObject({ type: "Vector2", default: "Vector2(0, 0)", description: expect.stringMatching(/relative to the node's parent/) });
    expect(ref.methods?.some((m) => m.name === "add_child")).toBe(false);
    expect(ref.totals).toEqual({ methods: ref.methods?.length, properties: ref.properties?.length, signals: 0, constants: 0, enums: 0, theme_items: 0 });
  });

  it("lists signals, constants, enums, virtual and vararg methods", async () => {
    const ref = await session.ok<Reference>("get_class_reference", { class: "Node", limit: 1000 });
    expect(byName(ref.signals, "child_entered_tree")).toMatchObject({ signature: "child_entered_tree(node: Node)", description: expect.any(String) });
    expect(byName(ref.constants, "NOTIFICATION_READY")).toMatchObject({ value: 13 });
    expect(byName(ref.enums, "ProcessMode").values).toMatchObject({ PROCESS_MODE_INHERIT: 0, PROCESS_MODE_DISABLED: 4 });
    expect(byName(ref.methods, "_ready")).toMatchObject({ signature: "_ready() -> void", flags: ["virtual"] });
    expect(byName(ref.methods, "rpc").flags).toContain("vararg");
    expect(byName(ref.methods, "rpc").signature).toMatch(/^rpc\(method: StringName, \.\.\.\) -> Error$/);
    expect(byName(ref.methods, "get_node").signature).toBe("get_node(path: NodePath) -> Node");
    expect(byName(ref.methods, "add_child").signature).toBe("add_child(node: Node, force_readable_name: bool = false, internal: Node.InternalMode = 0) -> void");
  });

  it("lists theme items of a Control", async () => {
    const ref = await session.ok<Reference>("get_class_reference", { class: "Button", sections: ["theme_items"], limit: 1000 });
    expect(Object.keys(ref)).not.toContain("methods");
    expect(byName(ref.theme_items, "font_color")).toMatchObject({ data_type: "color" });
    expect(byName(ref.theme_items, "normal")).toMatchObject({ data_type: "style" });
    expect(byName(ref.theme_items, "h_separation")).toMatchObject({ data_type: "constant" });
    expect(ref.totals).toEqual({ theme_items: ref.theme_items?.length });
  });

  it("filters by member name, adds inherited members on request and truncates per section", async () => {
    const own = await session.ok<Reference>("get_class_reference", { class: "Node2D", member: "VISIBLE" });
    expect(own.properties).toEqual([]);
    const inherited = await session.ok<Reference>("get_class_reference", { class: "Node2D", member: "visible", include_inherited: true });
    expect(byName(inherited.properties, "visible")).toMatchObject({ class: "CanvasItem", type: "bool" });
    expect(byName(inherited.methods, "is_visible_in_tree")).toMatchObject({ class: "CanvasItem" });
    expect(inherited.methods?.every((m) => m.name.includes("visible"))).toBe(true);
    const limited = await session.ok<Reference>("get_class_reference", { class: "Node", sections: ["methods"], limit: 3 });
    expect(limited.methods).toHaveLength(3);
    expect(limited.totals.methods).toBeGreaterThan(50);
    expect(limited.truncated).toBe(true);
  });

  it("describes a built-in type", async () => {
    const ref = await session.ok<Reference>("get_class_reference", { class: "Vector2", limit: 1000 });
    expect(ref).toMatchObject({ class: "Vector2", kind: "builtin", inherits: [], descriptions: true });
    expect(byName(ref.methods, "length")).toMatchObject({ signature: "length() -> float", flags: ["const"], description: expect.stringMatching(/length/) });
    expect(byName(ref.constants, "ZERO")).toMatchObject({ type: "Vector2", value: "Vector2(0, 0)" });
    expect(byName(ref.properties, "x")).toMatchObject({ type: "float" });
    expect(byName(ref.enums, "Axis").values).toEqual({ AXIS_X: 0, AXIS_Y: 1 });
  });

  it("describes a class_name of the project, with inner classes and inherited members", async () => {
    const ref = await session.ok<Reference>("get_class_reference", { class: "ScriptFixtureHelper" });
    expect(ref).toMatchObject({ class: "ScriptFixtureHelper", kind: "script", path: fixture("helper.gd"), inherits: ["Node", "Object"], descriptions: false });
    expect(ref.methods).toEqual([
      { name: "fire", signature: "fire(target: Node, times: int = 2) -> bool", return: "bool", flags: [] },
      { name: "make", signature: "make() -> ScriptFixtureHelper", return: "ScriptFixtureHelper", flags: ["static"] },
    ]);
    expect(ref.properties).toEqual([
      { name: "power", type: "int", exported: true, default: "3" },
      { name: "mode", type: "ScriptFixtureHelper.Mode", exported: false },
    ]);
    expect(ref.signals).toEqual([{ name: "fired", signature: "fired(power: int, target: Node)" }]);
    expect(ref.constants).toEqual([
      { name: "LIMIT", value: "10" },
      { name: "Inner", value: "class Inner" },
    ]);
    expect(ref.enums).toEqual([{ name: "Mode", values: { IDLE: 0, RUNNING: 4 }, bitfield: false }]);
    const inherited = await session.ok<Reference>("get_class_reference", { class: "ScriptFixtureHelper", member: "ready", include_inherited: true });
    expect(byName(inherited.signals, "ready")).toMatchObject({ class: "Node" });
  });

  it("suggests close names for an unknown class and refuses bad input", async () => {
    const err = await session.fail("get_class_reference", { class: "Nod2D" });
    expect(err.code).toBe("not_found");
    expect((err.data as { suggestions: string[] }).suggestions).toContain("Node2D");
    const project = await session.fail("get_class_reference", { class: "ScriptFixtureHelpr" });
    expect((project.data as { suggestions: string[] }).suggestions).toContain("ScriptFixtureHelper");
    expect((await session.fail("get_class_reference", {})).code).toBe("invalid_params");
    expect((await session.fail("get_class_reference", { class: "Node", sections: ["methods", "nope"] })).code).toBe("invalid_params");
    expect((await session.fail("get_class_reference", { class: "Node", sections: [] })).code).toBe("invalid_params");
    expect((await session.fail("get_class_reference", { class: "Node", limit: 0 })).code).toBe("invalid_params");
    expect((await session.fail("get_class_reference", { class: "Node", limit: 1001 })).code).toBe("invalid_params");
  });

  it("generates the descriptions once per Godot version and reuses them after a restart", async () => {
    const root = path.join(session.projectDir, ".godot", "mcp_max", "class_docs");
    const versions = fs.readdirSync(root);
    expect(versions).toHaveLength(1);
    const file = path.join(root, versions[0] as string, "extension_api.json");
    const stat = fs.statSync(file);
    expect(stat.size).toBeGreaterThan(1_000_000);
    // Nothing else is left in the cache folder.
    expect(fs.readdirSync(path.join(root, versions[0] as string))).toEqual(["extension_api.json"]);
    await session.restart(SCRIPT_FIXTURE_ERRORS);
    const started = Date.now();
    const ref = await session.ok<Reference>("get_class_reference", { class: "Sprite2D", sections: ["properties"], member: "texture" });
    expect(Date.now() - started).toBeLessThan(slowLimit(5_000));
    expect(byName(ref.properties, "texture").description).toMatch(/Texture2D/);
    expect(fs.statSync(file).mtimeMs).toBe(stat.mtimeMs);
  });
});
