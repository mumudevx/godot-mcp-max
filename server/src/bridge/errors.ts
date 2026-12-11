/**
 * Error codes. The first group is produced by the editor plugin and travels
 * over the wire; the second group is produced on the server side while
 * finding or talking to the editor.
 */
export type EditorErrorCode =
  | "invalid_params"
  | "unknown_method"
  | "not_found"
  | "internal"
  | "timeout"
  | "unsupported_version"
  | "editor_busy"
  | "game_not_running"
  | "already_exists"
  | "no_scene_open"
  | "already_playing"
  | "headless_editor"
  | "game_paused"
  | "game_exited"
  | "headless_game"
  | "game_not_drawing";

export type BridgeErrorCode =
  | "project_not_found"
  | "endpoint_missing"
  | "endpoint_invalid"
  | "connection_refused"
  | "connection_failed"
  | "unauthorized"
  | "protocol_mismatch"
  | "handshake_failed"
  | "disconnected";

export type GodotErrorCode = EditorErrorCode | BridgeErrorCode;

export interface GodotErrorInfo {
  code: string;
  message: string;
  hint?: string;
  data?: unknown;
}

/** An error with a stable code and an optional hint on how to fix it. */
export class GodotError extends Error {
  override name = "GodotError";
  readonly code: string;
  readonly hint: string | undefined;
  readonly data: unknown;

  constructor(code: GodotErrorCode | (string & {}), message: string, hint?: string, data?: unknown) {
    super(message);
    this.code = code;
    this.hint = hint;
    this.data = data;
  }

  toJSON(): GodotErrorInfo {
    const out: GodotErrorInfo = { code: this.code, message: this.message };
    if (this.hint !== undefined) out.hint = this.hint;
    if (this.data !== undefined) out.data = this.data;
    return out;
  }
}

export function isGodotError(value: unknown): value is GodotError {
  return value instanceof GodotError;
}
