import fs from "node:fs";
import path from "node:path";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import { BRIDGE_LINE } from "./runtime-tools.js";
import { actionEntry, keyEvent } from "./input-tools.js";
import { runArgsSection } from "./windowed.js";

/** The playtest fixture game, copied to res://playtest_fixture/. */
export const PLAYTEST_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "playtest");
export const PLAYTEST_MENU = "res://playtest_fixture/menu.tscn";
export const PLAYTEST_LEVEL = "res://playtest_fixture/level.tscn";
export const PLAYTEST_WORLD = "res://playtest_fixture/world3d.tscn";
export const PLAYTEST_UI = "res://playtest_fixture/ui.tscn";

/** Errors the playtest fixture provokes on purpose (Level.explode). */
export const PLAYTEST_ALLOWED_ERRORS: RegExp[] = [/Out of bounds get index '3'/, /Index p_index = 3 is out of bounds/];

/** move_* on physical WASD, jump on the Space keycode, pause on Escape. */
export const PLAYTEST_INPUT_SECTION = [
  "[input]",
  "",
  actionEntry("move_left", [keyEvent(65)]),
  actionEntry("move_right", [keyEvent(68)]),
  actionEntry("move_up", [keyEvent(87)]),
  actionEntry("move_down", [keyEvent(83)]),
  actionEntry("jump", [keyEvent(0, 32)], 0.5),
  actionEntry("pause", [keyEvent(0, 4194305)]),
  "",
].join("\n");

export interface PlaytestOptions {
  /** false leaves --headless out of the games' run arguments (windowed tests only). */
  headlessGame?: boolean;
}

/** Copies the playtest fixture into a project: bridge autoload, input map, menu as the main scene. */
export function addPlaytestFixture(dir: string, options: PlaytestOptions = {}): void {
  fs.cpSync(PLAYTEST_FIXTURE, path.join(dir, "playtest_fixture"), { recursive: true });
  const file = path.join(dir, "project.godot");
  let text = fs.readFileSync(file, "utf8");
  text = text.replace("[autoload]\n\n", `[autoload]\n\n${BRIDGE_LINE}\n`);
  text = text.replace(/^run\/main_scene=.*$/m, `run/main_scene="${PLAYTEST_MENU}"`);
  text += `\n${PLAYTEST_INPUT_SECTION}`;
  text += runArgsSection(options.headlessGame !== false);
  if (options.headlessGame === false) {
    // A smaller window in the top left corner, so it does not fully cover
    // (and on macOS stop the drawing of) a windowed game of another test
    // file opened in the middle of the screen.
    text = text.replace(
      "[display]\n\n",
      "[display]\n\nwindow/size/initial_position_type=0\nwindow/size/initial_position=Vector2i(40, 60)\nwindow/size/window_width_override=800\nwindow/size/window_height_override=450\n",
    );
  }
  fs.writeFileSync(file, text);
}

export async function startPlaytestSession(
  options: PlaytestOptions & { env?: NodeJS.ProcessEnv; headlessEditor?: boolean } = {},
): Promise<ToolSession> {
  return ToolSession.start((dir) => addPlaytestFixture(dir, options), {
    ...(options.env ? { env: options.env } : {}),
    ...(options.headlessEditor === false ? { headless: false } : {}),
  });
}
