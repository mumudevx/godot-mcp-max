import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { compareVersions } from "../../src/tools/manifest.js";
import { GODOT_BIN, godotEnv } from "./godot.js";

/**
 * The version of the Godot binary the tests run (GODOT_BIN), read once per
 * worker with `godot --version`, for example "4.5.stable.official.876b29033".
 * Tests of features that need a newer Godot than the oldest supported one
 * (4.5) are gated with the helpers of version-gate.ts: on an older binary they are
 * skipped, and the skipped test's name says why.
 */
let cached: string | null = null;

export function godotVersionText(): string {
  if (cached === null) {
    const out = execFileSync(GODOT_BIN, ["--headless", "--version"], { env: godotEnv(), encoding: "utf8", timeout: 60_000 });
    const line = out
      .split("\n")
      .map((l) => l.trim())
      .find((l) => /^\d+\.\d+/.test(l));
    if (!line) throw new Error(`Could not read the Godot version from ${GODOT_BIN} --version:\n${out}`);
    cached = line;
  }
  return cached;
}

/** "4.5", "4.6.1", ...: the numeric part of the version. */
export function godotVersion(): string {
  const match = /^(\d+\.\d+(?:\.\d+)?)/.exec(godotVersionText());
  return match?.[1] ?? "0.0";
}

/** True when the Godot under test is `version` or newer. */
export function godotAtLeast(version: string): boolean {
  return compareVersions(godotVersion(), version) >= 0;
}

/**
 * Why the Godot under test cannot run the suite as it is, or null. Godot 4.5
 * on macOS, run from an .app bundle, starts the games of a headless run
 * through Launch Services and they never count as started (fixed in 4.6), so
 * every test that plays a game would fail after 20 s; the plugin refuses
 * such a run with unsupported_version. The suite needs a copy of the
 * executable outside the bundle there.
 */
export function unusableGodotReason(): string | null {
  if (process.platform !== "darwin" || godotAtLeast("4.6")) return null;
  const candidates = GODOT_BIN.includes(path.sep)
    ? [GODOT_BIN]
    : (process.env.PATH ?? "").split(path.delimiter).map((dir) => path.join(dir, GODOT_BIN));
  let real = GODOT_BIN;
  for (const candidate of candidates) {
    try {
      real = fs.realpathSync(candidate);
      break;
    } catch {
      // Not in this folder.
    }
  }
  if (!real.includes(".app/Contents/MacOS/")) return null;
  return (
    `GODOT_BIN (${real}) is Godot ${godotVersion()} inside an .app bundle. On macOS, Godot 4.5 cannot start the ` +
    "headless games the tests play from a bundled editor. Copy the executable out of the bundle and sign the copy " +
    "for local use, then point GODOT_BIN at it:\n" +
    "  cp Godot.app/Contents/MacOS/Godot /some/folder/godot\n" +
    "  codesign --remove-signature /some/folder/godot && codesign --force -s - /some/folder/godot"
  );
}
