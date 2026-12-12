import { setTimeout as sleep } from "node:timers/promises";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { ToolSession } from "../helpers/project-tools.js";
import { trackPlayed } from "../helpers/scene-tools.js";
import { fixture, SCRIPT_FIXTURE_ERRORS, startScriptSession } from "../helpers/script-tools.js";

interface Entry {
  seq: number;
  time: number;
  kind: "message" | "warning" | "error";
  source: "editor" | "game";
  text: string;
  file?: string;
  line?: number;
  function?: string;
  engine_location?: string;
}

interface OutputLog {
  entries: Entry[];
  next: number;
  truncated: boolean;
  dropped: number;
  game_log: string;
}

interface ErrorEntry extends Entry {
  stack?: Array<{ file: string; line: number; function: string }>;
  count: number;
  last_seq?: number;
}

interface Errors {
  errors: ErrorEntry[];
  next: number;
  truncated: boolean;
  dropped: number;
}

const INTERNAL = "res://addons/godot_mcp_max/commands/internal_script_commands.gd";

async function waitFor<T>(read: () => Promise<T>, done: (value: T) => boolean, timeoutMs = 10_000): Promise<T> {
  const deadline = Date.now() + timeoutMs;
  let value = await read();
  while (!done(value)) {
    if (Date.now() > deadline) throw new Error(`condition not reached in time; last value: ${JSON.stringify(value).slice(0, 2000)}`);
    await sleep(100);
    value = await read();
  }
  return value;
}

describe("log tools", () => {
  let session: ToolSession;

  const say = async (kind: string, text: string, repeat = 1): Promise<void> => {
    await session.ok("internal.print", { kind, text, repeat });
  };

  beforeAll(async () => {
    session = await startScriptSession();
    // These tests count entries and sequence numbers exactly, so they start
    // once the editor has said what it says while starting: on Linux with
    // Godot 4.5 the "loading_editor_layout" progress lines came a few
    // seconds after the plugin answered, in the middle of the first test.
    // Wait until the log has been still for 2 s (60 s at most).
    const deadline = Date.now() + 60_000;
    let last = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    let stillSince = Date.now();
    while (Date.now() - stillSince < 2_000 && Date.now() < deadline) {
      await sleep(200);
      const next = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
      if (next !== last) {
        last = next;
        stillSince = Date.now();
      }
    }
  });

  afterEach(async () => {
    if (session?.editor.running) await session.ok("stop_scene");
  });

  afterAll(async () => {
    // The errors the tests print on purpose.
    await session?.stop([...SCRIPT_FIXTURE_ERRORS, /^log test /]);
  });

  it("reads new entries after a cursor, with kind, source, time and location", async () => {
    const start = await session.ok<OutputLog>("get_output_log", { limit: 1 });
    const before = Date.now();
    await say("message", "log test message");
    await say("warning", "log test warning");
    await say("error", "log test error");
    const log = await session.ok<OutputLog>("get_output_log", { since: start.next });
    expect(log.entries.map((e) => [e.kind, e.source, e.text])).toEqual([
      ["message", "editor", "log test message"],
      ["warning", "editor", "log test warning"],
      ["error", "editor", "log test error"],
    ]);
    expect(log.entries.map((e) => e.seq)).toEqual([start.next + 1, start.next + 2, start.next + 3]);
    expect(log).toMatchObject({ next: start.next + 3, truncated: false, dropped: 0, game_log: "file" });
    for (const entry of log.entries) expect(Math.abs(entry.time - before)).toBeLessThan(10_000);
    // push_error from a script: the script frame, with the engine's C++ location kept aside.
    expect(log.entries[2]).toMatchObject({ file: INTERNAL, line: expect.any(Number), function: "print_message", engine_location: expect.stringMatching(/\.cpp:\d+$/) });
    expect(await session.ok("get_output_log", { since: log.next })).toMatchObject({ entries: [], next: log.next });
  });

  it("filters by kind, source and text, without ANSI colour codes", async () => {
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    await say("message", "log test \u001b[31mred\u001b[0m text");
    await say("warning", "log test Filter Me");
    await say("error", "log test filter me too");
    const errors = await session.ok<OutputLog>("get_output_log", { since: start, kinds: ["error"] });
    expect(errors.entries.map((e) => e.text)).toEqual(["log test filter me too"]);
    const text = await session.ok<OutputLog>("get_output_log", { since: start, contains: "FILTER me" });
    expect(text.entries.map((e) => e.text)).toEqual(["log test Filter Me", "log test filter me too"]);
    const plain = await session.ok<OutputLog>("get_output_log", { since: start, kinds: ["message"] });
    expect(plain.entries.map((e) => e.text)).toEqual(["log test red text"]);
    expect((await session.ok<OutputLog>("get_output_log", { since: start, source: "editor" })).entries).toHaveLength(3);
    expect((await session.ok<OutputLog>("get_output_log", { since: start, source: "game" })).entries).toEqual([]);
    expect(errors.next).toBe(start + 3);
  });

  it("returns the newest entries over the limit, or pages from the oldest with tail false", async () => {
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    for (let i = 1; i <= 5; i += 1) await say("message", `log test page ${i}`);
    const tail = await session.ok<OutputLog>("get_output_log", { since: start, limit: 2 });
    expect(tail.entries.map((e) => e.text)).toEqual(["log test page 4", "log test page 5"]);
    expect(tail).toMatchObject({ truncated: true, next: start + 5 });
    const head = await session.ok<OutputLog>("get_output_log", { since: start, limit: 2, tail: false });
    expect(head.entries.map((e) => e.text)).toEqual(["log test page 1", "log test page 2"]);
    expect(head).toMatchObject({ truncated: true, next: start + 2 });
    const rest = await session.ok<OutputLog>("get_output_log", { since: head.next, limit: 10, tail: false });
    expect(rest.entries.map((e) => e.text)).toEqual(["log test page 3", "log test page 4", "log test page 5"]);
    expect(rest).toMatchObject({ truncated: false, next: start + 5 });
  });

  it("counts entries lost when the ring buffer wrapped", async () => {
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    await say("message", "log test flood", 2100);
    const log = await session.ok<OutputLog>("get_output_log", { since: start, limit: 2000 });
    expect(log.dropped).toBe(100);
    expect(log.entries).toHaveLength(2000);
    expect(log.next).toBe(start + 2100);
    expect(log.entries[0]?.seq).toBe(start + 101);
  });

  it("lists errors and warnings with their stack, folding identical ones", async () => {
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    await say("error", "log test repeated", 3);
    await say("warning", "log test warned");
    await say("message", "log test not an error");
    await say("error", "log test repeated");
    const result = await session.ok<Errors>("get_editor_errors", { since: start });
    expect(result.errors.map((e) => [e.kind, e.text, e.count])).toEqual([
      ["error", "log test repeated", 3],
      ["warning", "log test warned", 1],
      ["error", "log test repeated", 1],
    ]);
    expect(result.errors[0]).toMatchObject({ seq: start + 1, last_seq: start + 3, file: INTERNAL, function: "print_message" });
    expect(result.errors[0]?.stack?.[0]).toMatchObject({ file: INTERNAL, function: "print_message", line: expect.any(Number) });
    expect(result.errors[0]?.stack?.some((f) => f.function === "dispatch")).toBe(true);
    expect(result.next).toBe(start + 6);
    const errorsOnly = await session.ok<Errors>("get_editor_errors", { since: start, include_warnings: false });
    expect(errorsOnly.errors.map((e) => e.count)).toEqual([4]);
    const limited = await session.ok<Errors>("get_editor_errors", { since: start, limit: 1 });
    expect(limited.errors.map((e) => e.text)).toEqual(["log test repeated"]);
    expect(limited.errors[0]?.count).toBe(1);
    expect(limited.truncated).toBe(true);
  });

  it("clears the log the tools read and the Output panel", async () => {
    await say("error", "log test before clear");
    expect((await session.ok<{ text: string }>("internal.output_panel")).text).toContain("log test before clear");
    const cleared = await session.ok<{ cleared_entries: number; panel_cleared: boolean; next: number }>("clear_output");
    expect(cleared.cleared_entries).toBeGreaterThan(0);
    expect(cleared.panel_cleared).toBe(true);
    expect((await session.ok<{ text: string }>("internal.output_panel")).text.trim()).toBe("");
    expect(await session.ok("get_output_log")).toMatchObject({ entries: [], next: cleared.next, dropped: 0 });
    expect(await session.ok("get_editor_errors")).toMatchObject({ errors: [], next: cleared.next });
    await say("message", "log test after clear");
    const after = await session.ok<OutputLog>("get_output_log");
    expect(after.entries.map((e) => e.text)).toEqual(["log test after clear"]);
    expect(after.entries[0]?.seq).toBe(cleared.next + 1);
    // A second clear right away clears only what came since.
    expect(await session.ok("clear_output")).toMatchObject({ cleared_entries: 1, panel_cleared: true });
  });

  it("reads the output and errors of the game the editor runs", async () => {
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    const played = await session.ok<{ playing: boolean; pid?: number }>("play_scene", { mode: "custom", path: fixture("game_print.tscn") });
    trackPlayed(session, played);
    const log = await waitFor(
      () => session.ok<OutputLog>("get_output_log", { since: start, source: "game" }),
      (l) => l.entries.some((e) => e.kind === "error" && e.text.includes("Out of bounds")),
    );
    const texts = log.entries.map((e) => [e.kind, e.text]);
    expect(texts).toContainEqual(["message", "fixture game says hello"]);
    expect(texts).toContainEqual(["warning", "fixture game warning"]);
    expect(texts).toContainEqual(["error", "fixture game error"]);
    for (const entry of log.entries) expect(entry.source).toBe("game");
    expect(log.entries.find((e) => e.text === "fixture game error")).toMatchObject({ file: fixture("game_print.gd"), line: 9, function: "_ready" });
    expect(log.entries.find((e) => e.text === "fixture game warning")).toMatchObject({ file: fixture("game_print.gd"), line: 8 });
    // The runtime error reaches the editor through the log file and as the
    // debugger's break reason; it is logged once.
    expect(log.entries.filter((e) => e.text.includes("Out of bounds"))).toHaveLength(1);
    const scriptError = log.entries.find((e) => e.text.includes("Out of bounds"));
    expect(scriptError).toMatchObject({ kind: "error", file: fixture("game_print.gd"), line: 16, function: "_fail" });
    // The banner and empty lines of the log file are left out.
    expect(log.entries.some((e) => e.text.startsWith("Godot Engine v"))).toBe(false);
    expect(log.entries.some((e) => e.text.trim() === "")).toBe(false);

    const errors = await session.ok<Errors>("get_editor_errors", { since: start });
    const gameError = errors.errors.find((e) => e.source === "game" && e.text.includes("Out of bounds"));
    expect(gameError?.stack?.map((f) => [f.function, f.file, f.line])).toEqual([
      ["_fail", fixture("game_print.gd"), 16],
      ["_ready", fixture("game_print.gd"), 10],
    ]);
    // Editor entries are still there, and source "editor" leaves the game out.
    const editorOnly = await session.ok<OutputLog>("get_output_log", { since: start, source: "editor" });
    expect(editorOnly.entries.every((e) => e.source === "editor")).toBe(true);
    await session.ok("stop_scene");

    // A second run reads its own new log file from the start, once.
    const second = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    trackPlayed(session, await session.ok<{ pid?: number }>("play_scene", { mode: "custom", path: fixture("game_print.tscn") }));
    const again = await waitFor(
      () => session.ok<OutputLog>("get_output_log", { since: second, source: "game" }),
      (l) => l.entries.some((e) => e.text.includes("Out of bounds")),
    );
    expect(again.entries.filter((e) => e.text === "fixture game says hello")).toHaveLength(1);
  });

  it("reports a parse error that stops the game, with the script location", async () => {
    const path = "res://logs/broken_game.gd";
    const scene = "res://logs/broken_game.tscn";
    const good = "extends Node\n\n\nfunc _ready() -> void:\n\tprint(\"never\")\n\tget_tree().quit()\n";
    await session.ok("create_script", { path, content: good });
    await session.ok("create_scene", { path: scene, root_type: "Node" });
    await session.ok("attach_script", { path: ".", script: path });
    await session.ok("save_scene");
    // Broken on disk after attaching; the game loads the broken file.
    await session.ok("edit_script", { path, replacements: [{ old_text: "\tprint(\"never\")\n", new_text: "\tprint(\"never\" +)\n" }] });
    const start = (await session.ok<OutputLog>("get_output_log", { limit: 1 })).next;
    const played = await session.ok<{ pid?: number; stopped_at_error?: boolean }>("play_scene", { mode: "custom", path: scene });
    trackPlayed(session, played);
    const errors = await waitFor(
      () => session.ok<Errors>("get_editor_errors", { since: start }),
      (r) => r.errors.some((e) => e.source === "game" && e.file === path),
    );
    const parse = errors.errors.filter((e) => e.source === "game" && e.file === path);
    expect(parse).toEqual([
      expect.objectContaining({ kind: "error", source: "game", file: path, line: 5, text: expect.stringMatching(/Expected expression/), count: 1 }),
    ]);
    expect(parse[0]?.stack?.[0]).toMatchObject({ file: path, line: 5 });
    await session.ok("stop_scene");
  });

  it("refuses bad input", async () => {
    expect((await session.fail("get_output_log", { since: -1 })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { kinds: ["fatal"] })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { kinds: [] })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { source: "both" })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { limit: 0 })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { limit: 2001 })).code).toBe("invalid_params");
    expect((await session.fail("get_output_log", { tail: "yes" })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_errors", { limit: 2001 })).code).toBe("invalid_params");
    expect((await session.fail("get_editor_errors", { include_warnings: 1 })).code).toBe("invalid_params");
  });
});
