import { expect } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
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
  const unexpected = entries.filter((e) => e.kind === "error" && !allowed.some((re) => re.test(e.text)));
  expect(unexpected, "unexpected editor errors").toEqual([]);
}
