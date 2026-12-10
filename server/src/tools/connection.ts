import { setTimeout as sleep } from "node:timers/promises";
import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { defineTool } from "./manifest.js";

const POLL_INTERVAL_MS = 500;
const ATTEMPT_TIMEOUT_MS = 5_000;
/** Even the last attempt gets this long, so its failure reason is a real one. */
const MIN_ATTEMPT_TIMEOUT_MS = 250;

export const waitForEditor = defineTool({
  name: "wait_for_editor",
  toolset: "core",
  status: "stable",
  title: "Wait for the Godot editor",
  description:
    "Waits until the Godot editor for this project is open and its godot_mcp_max plugin accepts a connection, " +
    "then returns the editor's details: protocol, plugin_version, godot_version, project_path, headless, and " +
    "waited_seconds. Call this first in a session, after asking the user to open or restart the editor, or " +
    "after any tool reports that the editor disconnected. Returns at once if the editor is already connected. " +
    "On timeout the error names the last reason seen (project not found, endpoint file missing because the " +
    "editor is closed or the plugin is disabled, connection refused, unauthorized).",
  input: z.object({
    timeout_seconds: z
      .number()
      .min(1)
      .max(600)
      .default(60)
      .describe("How long to wait, in seconds (1 to 600). Default 60."),
  }),
  handler: async (args, ctx) => {
    const started = Date.now();
    const deadline = started + args.timeout_seconds * 1000;
    let last: GodotError | undefined;
    for (;;) {
      const remaining = deadline - Date.now();
      try {
        const attemptMs = Math.min(Math.max(remaining, MIN_ATTEMPT_TIMEOUT_MS), ATTEMPT_TIMEOUT_MS);
        const hello = await ctx.editor.connect({ timeoutMs: attemptMs });
        return {
          protocol: hello.protocol,
          plugin_version: hello.plugin_version,
          godot_version: hello.godot_version,
          project_path: hello.project_path,
          headless: hello.headless,
          waited_seconds: Math.round((Date.now() - started) / 100) / 10,
        };
      } catch (err) {
        last = err instanceof GodotError ? err : new GodotError("internal", String((err as Error)?.message ?? err));
      }
      const left = deadline - Date.now();
      if (left <= 0) break;
      await sleep(Math.min(POLL_INTERVAL_MS, left));
    }
    const reason = last ?? new GodotError("internal", "no attempt was made");
    throw new GodotError(
      "timeout",
      `The Godot editor was not reachable within ${args.timeout_seconds} s. Last reason (${reason.code}): ${reason.message}`,
      reason.hint,
      { last_error: { code: reason.code, message: reason.message } },
    );
  },
});
