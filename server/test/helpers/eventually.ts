import { slowLimit } from "./slow.js";

/**
 * Runs check until it stops throwing (an expect that holds), at most
 * timeoutMs (scaled by GODOT_MCP_MAX_TEST_SLOW), then throws its last error.
 * For states that come true at some point after a known time (a hold that
 * ends, a release after a disconnect): a fixed sleep before an exact
 * expectation fails on a loaded machine.
 */
export async function eventually(check: () => Promise<void> | void, timeoutMs = 5_000, intervalMs = 100): Promise<void> {
  const deadline = Date.now() + slowLimit(timeoutMs);
  for (;;) {
    try {
      await check();
      return;
    } catch (err) {
      if (Date.now() > deadline) throw err;
    }
    await new Promise((resolve) => setTimeout(resolve, intervalMs));
  }
}
