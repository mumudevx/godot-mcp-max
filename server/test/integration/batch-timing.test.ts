import { afterAll, beforeAll, expect, it } from "vitest";
import { ToolSession } from "../helpers/project-tools.js";
import { TOOL_MARKER_READY, TOOL_MARKER_STATIC, writeTimingProject } from "../helpers/timing-project.js";

/**
 * Timing of the project-wide batch and analysis tools on a generated project
 * of 300 scenes (11 nodes each, a binary tree of instancing) and 300 scripts
 * (plus the fixture project). Each tool runs once with an empty cache (cold)
 * and once more (cached). The bounds are documented in docs/wiki/Analysis.md;
 * they are about ten times what this machine measures, so a slower machine
 * passes and a tool that starts loading scenes does not.
 *
 * The project's last scene holds a @tool script that prints a marker from its
 * static initialiser and _ready: none of the tools may print it, because they
 * read files as text and never load, compile or run them.
 */

const COLD_MS = 5_000;
const CACHED_MS = 2_500;

const CALLS: Array<[string, Record<string, unknown>]> = [
  ["find_nodes_by_type", { type: "Label", project: true, where: { "theme_override_font_sizes/font_size": { op: "lt", value: 12 } } }],
  ["find_signal_connections", { project: true }],
  ["get_scene_dependencies", { scene: "res://perf/scenes/sc299.tscn", reverse: true }],
  ["cross_scene_set_property", { scenes: "perf/**", type: "Label", property: "visible", value: false }],
  ["find_unused_resources", {}],
  ["analyze_signal_flow", { project: true }],
  ["analyze_scene_complexity", { project: true }],
  ["find_script_references", { script: "PerfThing0" }],
  ["detect_circular_dependencies", {}],
  ["get_project_statistics", {}],
];

let session: ToolSession;

beforeAll(async () => {
  session = await ToolSession.start((dir) => writeTimingProject(dir, 300));
}, 400_000);

afterAll(async () => {
  await session?.stop();
});

it("every project-wide tool finishes within its bound on 300 scenes, cold and cached, without running tool scripts", async () => {
  const timings: Record<string, { cold: number; cached: number }> = {};
  for (const [method, params] of CALLS) {
    await session.ok("internal.project_index", { clear: true });
    let started = performance.now();
    const cold = await session.ok<Record<string, unknown>>(method, params);
    const coldMs = performance.now() - started;
    const afterCold = await session.ok<{ hits: number; misses: number }>("internal.project_index");
    started = performance.now();
    const cached = await session.ok<Record<string, unknown>>(method, params);
    const cachedMs = performance.now() - started;
    const afterCached = await session.ok<{ hits: number; misses: number }>("internal.project_index");
    timings[method] = { cold: Math.round(coldMs), cached: Math.round(cachedMs) };
    expect(cached, `${method} gives the same answer from the cache`).toEqual(method === "get_project_statistics" ? { ...cold, time_ms: cached.time_ms } : cold);
    expect(afterCold.misses, `${method} read files`).toBeGreaterThan(0);
    // Files are re-read only when they changed (or changed within the last 3 s).
    expect(afterCached.misses - afterCold.misses, `${method} re-read files on the second call`).toBe(0);
    expect(coldMs, `${method} cold`).toBeLessThan(COLD_MS);
    expect(cachedMs, `${method} cached`).toBeLessThan(CACHED_MS);
  }
  console.log(`M7B_TIMINGS ${JSON.stringify(timings)}`);
  const found = (await session.ok<{ total: number }>("find_nodes_by_type", { type: "Label", project: true, where: { "theme_override_font_sizes/font_size": { op: "lt", value: 12 } } })).total;
  // Font sizes 8 + (i % 16) for 300 scenes: i % 16 < 4.
  expect(found).toBe(Array.from({ length: 300 }, (_, i) => i).filter((i) => i % 16 < 4).length);
  expect(session.editor.output).not.toContain(TOOL_MARKER_STATIC);
  expect(session.editor.output).not.toContain(TOOL_MARKER_READY);
}, 600_000);
