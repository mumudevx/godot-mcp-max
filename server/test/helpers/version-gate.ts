import { describe, it } from "vitest";
import { godotAtLeast, godotVersion } from "./godot-version.js";

/**
 * Version gates for tests of features that need a newer Godot than the
 * oldest supported one (4.5). On an older binary the test is registered as
 * skipped and its name says what it needs and why.
 */

function gateNote(version: string, reason: string): string {
  return ` [skipped: needs Godot ${version}+ (${reason}); this is ${godotVersion()}]`;
}

/**
 * `it` that only runs on Godot `version` or newer. On an older Godot the test
 * is registered as skipped, with the reason in its name.
 */
export function itSince(version: string, reason: string): typeof it {
  if (godotAtLeast(version)) return it;
  const skipped = ((name: string, ...rest: unknown[]) =>
    (it.skip as (...args: unknown[]) => void)(name + gateNote(version, reason), ...rest)) as unknown as typeof it;
  return skipped;
}

/** `describe` that only runs on Godot `version` or newer (see itSince). */
export function describeSince(version: string, reason: string): typeof describe {
  if (godotAtLeast(version)) return describe;
  const skipped = ((name: string, ...rest: unknown[]) =>
    (describe.skip as (...args: unknown[]) => void)(name + gateNote(version, reason), ...rest)) as unknown as typeof describe;
  return skipped;
}
