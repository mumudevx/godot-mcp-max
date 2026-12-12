import { expect } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { godotAtLeast } from "./godot-version.js";
import { RawClient } from "./raw-client.js";

export interface LogEntry {
  seq: number;
  kind: "error" | "warning" | "message";
  text: string;
  file?: string;
  line?: number;
  function?: string;
}

/** Reads the editor's log buffer through internal.get_logs. */
export async function fetchLogs(endpoint: Endpoint, since = 0): Promise<LogEntry[]> {
  const client = await RawClient.authenticated(endpoint.port, endpoint.token);
  try {
    const response = await client.request("logs", "internal.get_logs", { since });
    if (response.ok !== true) throw new Error(`internal.get_logs failed: ${JSON.stringify(response)}`);
    return (response.result as { entries: LogEntry[] }).entries;
  } finally {
    client.close();
  }
}

/**
 * Asserts that the editor logged no errors except the ones matching the
 * given patterns (errors a test provoked on purpose).
 */
export async function expectNoUnexpectedErrors(endpoint: Endpoint, allowed: RegExp[] = []): Promise<void> {
  const entries = await fetchLogs(endpoint);
  const known = [...allowed, ...engineNoise()];
  const unexpected = entries.filter((e) => e.kind === "error" && !known.some((re) => re.test(e.text)));
  expect(unexpected, "unexpected editor errors").toEqual([]);
}

/**
 * Errors an older engine logs on its own during normal editing, which the
 * tools cannot avoid. Godot 4.5 defers EditorNode::_set_main_scene_state with
 * the scene root as an argument; when that scene is closed before the call
 * runs (closing or reopening a scene right after switching to it), the call
 * fails with this error and does nothing. Godot 4.6 no longer logs it.
 */
export function engineNoise(): RegExp[] {
  if (godotAtLeast("4.6")) return [];
  return [/^Error calling deferred method: 'EditorNode::EditorNode::_set_main_scene_state': Cannot convert argument 2 from Object to Object\.$/];
}
