/**
 * Scale for the time limits of speed checks ("fills 250 000 cells in under
 * 5 s"). The limits are measured on a developer machine; a loaded CI runner
 * is slower, so CI sets GODOT_MCP_MAX_TEST_SLOW (for example 3) and every
 * such limit is multiplied by it. Default 1.
 */
export const SLOW_FACTOR: number = (() => {
  const raw = Number(process.env.GODOT_MCP_MAX_TEST_SLOW ?? "1");
  return Number.isFinite(raw) && raw >= 1 ? raw : 1;
})();

/** A time limit in milliseconds, scaled by SLOW_FACTOR. */
export function slowLimit(ms: number): number {
  return ms * SLOW_FACTOR;
}
