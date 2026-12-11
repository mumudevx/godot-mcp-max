import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import { BRIDGE_LINE } from "./runtime-tools.js";
import { runArgsSection } from "./windowed.js";

/** The input fixture game, copied to res://input_fixture/. */
export const INPUT_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "input");
export const INPUT_MAIN = "res://input_fixture/main.tscn";
export const INPUT_LOOK3D = "res://input_fixture/look3d.tscn";

/** Errors the input fixture provokes on purpose (InputProbe.explode). */
export const INPUT_ALLOWED_ERRORS: RegExp[] = [/Out of bounds get index '3'/];

const key = (physical: number, keycode = 0): string =>
  `Object(InputEventKey,"resource_local_to_scene":false,"resource_name":"","device":-1,"window_id":0,"alt_pressed":false,"shift_pressed":false,"ctrl_pressed":false,"meta_pressed":false,"pressed":false,"keycode":${keycode},"physical_keycode":${physical},"key_label":0,"unicode":0,"location":0,"echo":false,"script":null)`;
const joyMotion = (axis: number, value: number): string =>
  `Object(InputEventJoypadMotion,"resource_local_to_scene":false,"resource_name":"","device":-1,"axis":${axis},"axis_value":${value.toFixed(1)},"script":null)`;
const joyButton = (button: number): string =>
  `Object(InputEventJoypadButton,"resource_local_to_scene":false,"resource_name":"","device":-1,"button_index":${button},"pressure":0.0,"pressed":false,"script":null)`;
const mouseButton = (button: number): string =>
  `Object(InputEventMouseButton,"resource_local_to_scene":false,"resource_name":"","device":-1,"window_id":0,"alt_pressed":false,"shift_pressed":false,"ctrl_pressed":false,"meta_pressed":false,"button_mask":0,"position":Vector2(0, 0),"global_position":Vector2(0, 0),"factor":1.0,"button_index":${button},"canceled":false,"pressed":false,"double_click":false,"script":null)`;
const action = (name: string, events: string[], deadzone = 0.2): string =>
  `${name}={\n"deadzone": ${deadzone},\n"events": [${events.join("\n, ")}]\n}`;

/** An input map key event (physical keycode, or keycode), as project.godot stores it. */
export const keyEvent = key;
/** An input map action entry of project.godot. */
export const actionEntry = action;

/**
 * The fixture's input map, written as the editor's Input Map tab writes it:
 * move_* on physical WASD and the left stick, jump on the Space keycode and
 * joypad A, fire on the left mouse button.
 */
export const INPUT_SECTION = [
  "[input]",
  "",
  action("move_left", [key(65), joyMotion(0, -1)]),
  action("move_right", [key(68), joyMotion(0, 1)]),
  action("move_up", [key(87), joyMotion(1, -1)]),
  action("move_down", [key(83), joyMotion(1, 1)]),
  action("jump", [key(0, 32), joyButton(0)], 0.5),
  action("fire", [mouseButton(1)]),
  "",
].join("\n");

export interface InputFixtureOptions {
  /** false leaves --headless out of the games' run arguments (windowed tests only). */
  headlessGame?: boolean;
  /** Extra project.godot text appended at the end. */
  extraProjectText?: string;
}

/** Copies the input fixture into a project with its autoload, the bridge and its input map. */
export function addInputFixture(dir: string, options: InputFixtureOptions = {}): void {
  fs.cpSync(INPUT_FIXTURE, path.join(dir, "input_fixture"), { recursive: true });
  const file = path.join(dir, "project.godot");
  let text = fs.readFileSync(file, "utf8");
  const lines = ['InputProbe="*res://input_fixture/probe.gd"', BRIDGE_LINE];
  text = text.replace("[autoload]\n\n", `[autoload]\n\n${lines.join("\n")}\n`);
  text += `\n${INPUT_SECTION}`;
  text += runArgsSection(options.headlessGame !== false);
  if (options.extraProjectText) text += `\n${options.extraProjectText}\n`;
  fs.writeFileSync(file, text);
}

export async function startInputSession(
  options: InputFixtureOptions & { env?: NodeJS.ProcessEnv; mutate?: (dir: string) => void; headlessEditor?: boolean } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addInputFixture(dir, options);
      options.mutate?.(dir);
    },
    {
      ...(options.env ? { env: options.env } : {}),
      ...(options.headlessEditor === false ? { headless: false } : {}),
    },
  );
}

/** Runs GDScript in the running game and returns what it returned. */
export async function inGame<T = unknown>(session: ToolSession, code: string): Promise<T> {
  const result = await session.ok<{ returned: T; errors: unknown[] }>("execute_game_script", { code });
  return result.returned;
}

export interface ProbeEvent {
  where: string;
  class: string;
  text: string;
  frame: number;
  physics_frame: number;
  pressed?: boolean;
  keycode?: number;
  physical_keycode?: number;
  unicode?: number;
  shift?: boolean;
  ctrl?: boolean;
  button?: number;
  double_click?: boolean;
  position?: [number, number];
  global_position?: [number, number];
  relative?: [number, number];
  mask?: number;
  action?: string;
  strength?: number;
}

export interface ProbeState {
  jump: boolean;
  jump_just_pressed: boolean;
  jump_just_released: boolean;
  jump_strength: number;
  fire: boolean;
  axis: number;
  vector: [number, number];
  key_w: boolean;
  physical_w: boolean;
  key_shift: boolean;
  mouse_left: boolean;
  mouse_mask: number;
  joy_a: boolean;
  joy_left_x: number;
  mouse: [number, number];
  global_mouse: [number, number];
}

export interface ProbePoll {
  step: "process" | "physics";
  frame: number;
  physics_frame: number;
  state: ProbeState;
}

/** Clears the probe's records. */
export async function clearProbe(session: ToolSession): Promise<void> {
  await inGame(session, "InputProbe.clear()\nreturn true");
}

export async function probeEvents(session: ToolSession, where = "input"): Promise<ProbeEvent[]> {
  const events = await inGame<ProbeEvent[]>(session, "return InputProbe.events");
  return where === "*" ? events : events.filter((e) => e.where === where);
}

export async function probePolls(session: ToolSession, step?: "process" | "physics"): Promise<ProbePoll[]> {
  const polls = await inGame<ProbePoll[]>(session, "return InputProbe.polls");
  return step ? polls.filter((p) => p.step === step) : polls;
}

/** The input state the game polls right now. */
export async function probeState(session: ToolSession): Promise<ProbeState> {
  return inGame<ProbeState>(session, "return InputProbe.state()");
}

/** Every input of the probe's state is released. */
export function expectReleased(state: ProbeState): void {
  expect({
    jump: state.jump,
    fire: state.fire,
    axis: state.axis,
    vector: state.vector,
    key_w: state.key_w,
    physical_w: state.physical_w,
    key_shift: state.key_shift,
    mouse_left: state.mouse_left,
    mouse_mask: state.mouse_mask,
    joy_a: state.joy_a,
  }).toEqual({ jump: false, fire: false, axis: 0, vector: [0, 0], key_w: false, physical_w: false, key_shift: false, mouse_left: false, mouse_mask: 0, joy_a: false });
}
