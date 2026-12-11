import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import { REPO_ROOT } from "./paths.js";
import { ToolSession } from "./project-tools.js";
import { addSceneFixture } from "./scene-tools.js";

/** Scripts and scenes the script tests need, copied to res://script_fixture/. */
export const SCRIPT_FIXTURE = path.join(REPO_ROOT, "test", "fixtures", "scripts");
export const SCRIPT_DIR = "res://script_fixture";

/** res:// path of a file in the script fixture. */
export const fixture = (name: string): string => `${SCRIPT_DIR}/${name}`;

/**
 * Files with exact bytes (line endings, BOM, size) are written at test time
 * so no git setting can change them.
 */
export function writeGeneratedScripts(dir: string): void {
  const out = path.join(dir, "script_fixture");
  fs.writeFileSync(path.join(out, "crlf.gd"), "extends Node\r\n\r\nvar a: int = 1\r\nvar b: int = 2\r\n");
  fs.writeFileSync(path.join(out, "no_newline.gd"), "extends Node\n\nvar a: int = 1");
  fs.writeFileSync(path.join(out, "spaces.gd"), "extends Node\n\n\nfunc f() -> int:\n    var x: int = 1\n    return x\n");
  fs.writeFileSync(path.join(out, "unicode.gd"), 'extends Node\n## Grüße, 日本語 and emoji 🎮.\n\nvar label: String = "çağrı ⚔"\n');
  const big = ["extends Node", "", ...Array.from({ length: 4998 }, (_, i) => `var v${i}: int = ${i}`)];
  fs.writeFileSync(path.join(out, "big.gd"), `${big.join("\n")}\n`);
}

export async function startScriptSession(
  options: { mutate?: (dir: string) => void; env?: NodeJS.ProcessEnv; lspPort?: number | false } = {},
): Promise<ToolSession> {
  return ToolSession.start(
    (dir) => {
      addSceneFixture(dir);
      fs.cpSync(SCRIPT_FIXTURE, path.join(dir, "script_fixture"), { recursive: true });
      writeGeneratedScripts(dir);
      options.mutate?.(dir);
    },
    {
      ...(options.env ? { env: options.env } : {}),
      ...(options.lspPort !== undefined ? { lspPort: options.lspPort } : {}),
    },
  );
}

/** Absolute file path of a res:// path in the session's project. */
export function diskPath(session: ToolSession, resPath: string): string {
  return path.join(session.projectDir, resPath.replace(/^res:\/\//, ""));
}

export function readBytes(session: ToolSession, resPath: string): Buffer {
  return fs.readFileSync(diskPath(session, resPath));
}

export function readText(session: ToolSession, resPath: string): string {
  return readBytes(session, resPath).toString("utf8");
}

export function writeText(session: ToolSession, resPath: string, text: string): void {
  fs.mkdirSync(path.dirname(diskPath(session, resPath)), { recursive: true });
  fs.writeFileSync(diskPath(session, resPath), text);
}

/** The revision read_script reports: first 16 hex digits of the SHA-256 of the bytes. */
export function revisionOf(bytes: Buffer | string): string {
  return crypto.createHash("sha256").update(bytes).digest("hex").slice(0, 16);
}

export interface Diagnostic {
  line: number;
  column?: number;
  code?: string;
  message: string;
}

export interface DiagnosticsResult {
  valid: boolean | null;
  errors: Diagnostic[];
  warnings?: Diagnostic[];
  diagnostics: "language_server" | "compile";
  warnings_checked?: boolean;
  fallback_reason?: string;
}

export interface OpenTab {
  path: string;
  current: boolean;
  unsaved: boolean | null;
  text?: string | null;
}

export interface ScriptTabs {
  tabs: OpenTab[];
  dialogs: Array<{ class: string; title: string; text: string }>;
}

export async function tabs(session: ToolSession): Promise<ScriptTabs> {
  return session.ok<ScriptTabs>("internal.script_tabs");
}

/** Asserts that no dialog of the editor is visible. */
export async function expectNoDialogs(session: ToolSession): Promise<void> {
  expect((await tabs(session)).dialogs).toEqual([]);
}

/**
 * Errors the editor logs because of the scene fixture's broken files, plus
 * errors of scripts a test made broken on purpose (matched per test).
 */
export { SCENE_FIXTURE_ERRORS as SCRIPT_FIXTURE_ERRORS } from "./scene-tools.js";
