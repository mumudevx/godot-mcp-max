import type { EditorClient, HelloInfo } from "./editor-client.js";
import { readEndpoint, type Endpoint } from "./discovery.js";
import { GodotError } from "./errors.js";

const POLL_MS = 200;
const CONNECT_ATTEMPT_MS = 2_000;

const sleep = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

/** The endpoint file of the project, or null while there is none. */
export function currentEndpoint(projectDir: string): Endpoint | null {
  try {
    return readEndpoint(projectDir);
  } catch {
    return null;
  }
}

export interface FollowOptions {
  /** The endpoint that must be replaced (by pid or token, see `by`). */
  previous: Endpoint;
  /** "pid": a new editor process; "token": a new plugin instance. */
  by: "pid" | "token";
  timeoutMs: number;
  /**
   * Called about every second while the old endpoint is still there; may
   * throw to stop waiting (for example when the editor refused to restart).
   */
  whileOld?: () => Promise<void>;
}

/**
 * Waits until the project's endpoint file names a new editor process or
 * plugin instance, then drops the old connection and connects to the new
 * one. Returns the new endpoint and hello. Throws timeout when nothing new
 * answers in time.
 */
export async function followEditor(
  editor: EditorClient,
  projectDir: string,
  options: FollowOptions,
): Promise<{ endpoint: Endpoint; hello: HelloInfo }> {
  const deadline = Date.now() + options.timeoutMs;
  let lastCheck = 0;
  let lastError: unknown = null;
  while (Date.now() < deadline) {
    const endpoint = currentEndpoint(projectDir);
    const isNew =
      endpoint !== null &&
      (options.by === "pid" ? endpoint.pid !== options.previous.pid : endpoint.token !== options.previous.token);
    if (isNew) {
      editor.close();
      try {
        const hello = await editor.connect({ timeoutMs: CONNECT_ATTEMPT_MS });
        return { endpoint, hello };
      } catch (error) {
        lastError = error;
      }
    } else if (endpoint !== null && options.whileOld && Date.now() - lastCheck >= 1_000) {
      lastCheck = Date.now();
      await options.whileOld();
    }
    await sleep(POLL_MS);
  }
  const detail = lastError instanceof Error ? ` Last connection error: ${lastError.message}` : "";
  throw new GodotError(
    "timeout",
    `No new editor ${options.by === "pid" ? "process" : "plugin instance"} answered within ${options.timeoutMs / 1000} s.${detail}`,
    "Check the editor: it may show a dialog, be importing, or have failed to start. wait_for_editor reconnects when it is back.",
  );
}
