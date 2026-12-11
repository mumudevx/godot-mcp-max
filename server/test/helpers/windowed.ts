
/**
 * Helpers for the windowed tests (the `windowed` vitest project, run with
 * `npm run test:windowed`, one file at a time).
 *
 * macOS stops drawing a window whose occlusion state is not visible: a game
 * or editor window that other windows cover reports
 * DisplayServer.window_can_draw() false and the capture tools fail with
 * game_not_drawing. Test windows are therefore opened always on top (the
 * engine's --always-on-top command-line option), so the windows of other
 * applications cannot cover them, and the windowed files run one at a time,
 * so test windows do not cover each other. Always on top changes the
 * window level only, not the keyboard focus. These settings go into the
 * temporary test project only (its run arguments), never into the plugin
 * or a user's project.
 */

export const WINDOWED = process.env.GODOT_MCP_MAX_WINDOWED_TESTS === "1";

/**
 * Command-line options of a windowed test game (the project's main run
 * arguments). The dummy audio driver keeps test games silent.
 */
export const WINDOWED_GAME_ARGS = "--always-on-top --audio-driver Dummy";

/**
 * Extra command-line options of a windowed test editor: silent, and not
 * always on top. The editor opens maximised; on top it would hide the whole
 * screen, and a smaller editor window changes what its 3D and 2D views show
 * (tried: the pixel tests of the editor views then fail). The editor's
 * captures wait for a redraw themselves, and the game window, opened after
 * the editor and always on top, stays in front of it.
 */
export const WINDOWED_EDITOR_ARGS = ["--audio-driver", "Dummy"];

/** The run-arguments line a test project gets for its games. */
export function runArgsSection(headlessGame: boolean): string {
  return `\n[editor]\n\nrun/main_run_args="${headlessGame ? "--headless" : WINDOWED_GAME_ARGS}"\n`;
}

let retries = 0;

/** How many calls were retried after game_not_drawing in this worker. */
export function windowedRetryCount(): number {
  return retries;
}

/** True for an error (a tool error object or a thrown GodotError) with the code game_not_drawing. */
export function isNotDrawing(error: unknown): boolean {
  return typeof error === "object" && error !== null && (error as { code?: unknown }).code === "game_not_drawing";
}

/** Logs one retry so the count shows in the run output. */
export function logRetry(what: string): void {
  retries += 1;
  console.warn(`[windowed retry ${retries}] ${what} got game_not_drawing; retrying once.`);
}

/**
 * Runs fn, and once more when it fails with game_not_drawing in a windowed
 * run (logged). Other failures and a second game_not_drawing are thrown.
 */
export async function retryNotDrawing<T>(what: string, fn: () => Promise<T>): Promise<T> {
  try {
    return await fn();
  } catch (err) {
    if (!WINDOWED || !isNotDrawing(err)) throw err;
    logRetry(what);
    await new Promise((resolve) => setTimeout(resolve, 500));
    return fn();
  }
}
