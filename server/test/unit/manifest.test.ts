import { z } from "zod";
import { describe, expect, it } from "vitest";
import {
  assertUniqueNames,
  compareVersions,
  defineTool,
  ManifestError,
  selectTools,
  type ToolDefinition,
} from "../../src/tools/manifest.js";
import { ALL_TOOLS } from "../../src/server.js";

function tool(name: string, toolset: string, status: ToolDefinition["status"]): ToolDefinition {
  return defineTool({
    name,
    toolset,
    status,
    title: name,
    description: name,
    input: z.object({}),
    handler: async () => ({}),
  });
}

const tools = [
  tool("a_stable_core", "core", "stable"),
  tool("b_wip_core", "core", "wip"),
  tool("c_stable_scene", "scene", "stable"),
  tool("d_deferred_scene", "scene", "deferred"),
  tool("e_wip_scene", "scene", "wip"),
];

const names = (list: ToolDefinition[]): string[] => list.map((t) => t.name);

describe("selectTools", () => {
  it("hides wip and deferred tools by default", () => {
    expect(names(selectTools(tools, { includeWip: false }))).toEqual(["a_stable_core", "c_stable_scene"]);
  });

  it("shows wip tools with the flag, never deferred ones", () => {
    expect(names(selectTools(tools, { includeWip: true }))).toEqual([
      "a_stable_core",
      "b_wip_core",
      "c_stable_scene",
      "e_wip_scene",
    ]);
  });

  it("limits to the requested toolsets", () => {
    expect(names(selectTools(tools, { includeWip: false, toolsets: ["scene"] }))).toEqual(["c_stable_scene"]);
    expect(names(selectTools(tools, { includeWip: true, toolsets: ["core"] }))).toEqual(["a_stable_core", "b_wip_core"]);
    expect(names(selectTools(tools, { includeWip: false, toolsets: ["nothing"] }))).toEqual([]);
  });

  it("rejects duplicate names", () => {
    const dup = [...tools, tool("a_stable_core", "scene", "wip")];
    expect(() => selectTools(dup, { includeWip: false })).toThrow(ManifestError);
    expect(() => assertUniqueNames(dup)).toThrow(/a_stable_core/);
  });
});

describe("the shipped manifest", () => {
  it("has unique names and exactly the two M0 tools, both stable in core", () => {
    expect(() => assertUniqueNames(ALL_TOOLS)).not.toThrow();
    expect(ALL_TOOLS.map((t) => [t.name, t.toolset, t.status])).toEqual([
      ["wait_for_editor", "core", "stable"],
      ["get_project_info", "core", "stable"],
    ]);
    for (const t of ALL_TOOLS) expect(t.description.length).toBeGreaterThan(80);
  });
});

describe("compareVersions", () => {
  it("compares dotted versions with an optional status suffix", () => {
    expect(compareVersions("4.7.2-stable", "4.5")).toBe(1);
    expect(compareVersions("4.5", "4.5.0")).toBe(0);
    expect(compareVersions("4.4.1-stable", "4.5")).toBe(-1);
  });
});
