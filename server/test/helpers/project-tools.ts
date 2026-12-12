import fs from "node:fs";
import path from "node:path";
import { expect } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "./editor-logs.js";
import { assertNoEditorsLeft, createTestProject, startEditor, type GodotEditor } from "./godot.js";
import { ADDON_DIR } from "./paths.js";
import { RawClient } from "./raw-client.js";
import { isNotDrawing, logRetry, WINDOWED } from "./windowed.js";

/** search_in_files skips files larger than this many bytes. */
export const MAX_SEARCH_FILE_BYTES = 2 * 1024 * 1024;

/**
 * Files generated at test time instead of being committed: one exactly at
 * the search size limit and one a byte over it.
 */
export function writeGeneratedFiles(dir: string): void {
  const head = "needle_at_limit\n";
  const filler = "x".repeat(MAX_SEARCH_FILE_BYTES - head.length - 1) + "\n";
  fs.writeFileSync(path.join(dir, "data", "at_limit.txt"), head + filler);
  fs.writeFileSync(path.join(dir, "data", "big.txt"), head + filler + "y");
  expect(fs.statSync(path.join(dir, "data", "at_limit.txt")).size).toBe(MAX_SEARCH_FILE_BYTES);
  expect(fs.statSync(path.join(dir, "data", "big.txt")).size).toBe(MAX_SEARCH_FILE_BYTES + 1);
}

export interface ToolError {
  code: string;
  message: string;
  hint?: string;
  data?: Record<string, unknown>;
}

/** A started editor on a fresh fixture copy plus a raw protocol client. */
export class ToolSession {
  private nextId = 1;

  private constructor(
    public editor: GodotEditor,
    public client: RawClient,
  ) {}

  static async start(
    mutate?: (dir: string) => void,
    options: { env?: NodeJS.ProcessEnv; lspPort?: number | false; headless?: boolean } = {},
  ): Promise<ToolSession> {
    const projectDir = await createTestProject({
      mutate: (dir) => {
        writeGeneratedFiles(dir);
        mutate?.(dir);
      },
    });
    const editor = await startEditor({
      projectDir,
      removeProjectOnStop: true,
      ...(options.env ? { env: options.env } : {}),
      ...(options.lspPort !== undefined ? { lspPort: options.lspPort } : {}),
      ...(options.headless !== undefined ? { headless: options.headless } : {}),
    });
    const endpoint = editor.endpoint as Endpoint;
    const client = await RawClient.authenticated(endpoint.port, endpoint.token);
    const session = new ToolSession(editor, client);
    session.env = options.env;
    return session;
  }

  /** Extra environment of the editor, also used by restart(). */
  env: NodeJS.ProcessEnv | undefined;

  get projectDir(): string {
    return this.editor.projectDir;
  }

  /** Calls a method and returns the raw response. */
  async raw(method: string, params: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    try {
      return await this.client.request(this.nextId++, method, params, 60_000);
    } catch (err) {
      // When the editor went away (a crash), its last output says why.
      if (err instanceof Error && /connection closed/.test(err.message) && !this.editor.running) {
        err.message += `\nThe editor exited while ${method} ran. Its last output:\n${this.editor.output.slice(-4000)}`;
      }
      throw err;
    }
  }

  /** Calls a method that must succeed and returns its result. */
  async ok<T = Record<string, unknown>>(method: string, params: Record<string, unknown> = {}): Promise<T> {
    let response = await this.raw(method, params);
    // A windowed run retries a capture once when the window was not drawing
    // (see helpers/windowed.ts); each retry is logged.
    if (WINDOWED && response.ok !== true && isNotDrawing(response.error)) {
      logRetry(method);
      await new Promise((resolve) => setTimeout(resolve, 500));
      response = await this.raw(method, params);
    }
    expect(response.ok, `${method} ${JSON.stringify(params)} -> ${JSON.stringify(response).slice(0, 800)}`).toBe(true);
    return response.result as T;
  }

  /** Calls a method that must fail and returns its error. */
  async fail(method: string, params: Record<string, unknown> = {}): Promise<ToolError> {
    const response = await this.raw(method, params);
    expect(response.ok, `${method} ${JSON.stringify(params)} should fail -> ${JSON.stringify(response).slice(0, 800)}`).toBe(false);
    return response.error as ToolError;
  }

  /**
   * Checks the log, stops the editor (keeping the project), and starts a
   * fresh editor on the same project folder.
   */
  async restart(allowedErrors: RegExp[] = []): Promise<void> {
    this.client.close();
    try {
      if (this.editor.running && this.editor.endpoint) await expectNoUnexpectedErrors(this.editor.endpoint, allowedErrors);
    } finally {
      await this.editor.stop({ keepProject: true });
    }
    const projectDir = this.editor.projectDir;
    this.editor = await startEditor({ projectDir, removeProjectOnStop: true, ...(this.env ? { env: this.env } : {}) });
    const endpoint = this.editor.endpoint as Endpoint;
    this.client = await RawClient.authenticated(endpoint.port, endpoint.token);
  }

  /**
   * Follows an editor that restarted itself as process newPid (see
   * GodotEditor.followRestart) and connects to it.
   */
  async followRestart(newPid: number): Promise<void> {
    this.client.close();
    const endpoint = await this.editor.followRestart(newPid);
    this.client = await RawClient.authenticated(endpoint.port, endpoint.token);
  }

  /** Connects again after the plugin restarted (a new token in the endpoint file). */
  async reconnect(previousToken: string, timeoutMs = 30_000): Promise<Endpoint> {
    this.client.close();
    const file = path.join(this.projectDir, ".godot", "mcp_max", "endpoint.json");
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      try {
        const endpoint = JSON.parse(fs.readFileSync(file, "utf8")) as Endpoint;
        if (endpoint.token !== previousToken && endpoint.pid === this.editor.pid) {
          this.client = await RawClient.authenticated(endpoint.port, endpoint.token);
          this.editor.endpoint = endpoint;
          return endpoint;
        }
      } catch {
        // Not written yet.
      }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    throw new Error(`No new plugin instance wrote ${file} within ${timeoutMs} ms. Output:\n${this.editor.output}`);
  }

  /** The text of project.godot on disk. */
  projectFile(): string {
    return fs.readFileSync(path.join(this.projectDir, "project.godot"), "utf8");
  }

  /** Checks the log, then stops the editor and removes the project. */
  async stop(allowedErrors: RegExp[] = []): Promise<void> {
    try {
      this.client.close();
      if (this.editor.running && this.editor.endpoint) await expectNoUnexpectedErrors(this.editor.endpoint, allowedErrors);
    } finally {
      await this.editor.stop();
      assertNoEditorsLeft();
    }
  }
}

/** Paths that must be refused by every tool that takes a path. */
export const TRAVERSAL_PATHS = ["res://../x", "../x", "res://a/../../x", "/etc/passwd", "user://x", "C:\\x", "C:/x", "http://example.com/x"];

/** File names directly in a folder of the real addon, sorted like the plugin sorts them. */
export function addonListing(relative = ""): { dirs: string[]; files: string[] } {
  const dir = path.join(ADDON_DIR, relative);
  const entries = fs.readdirSync(dir, { withFileTypes: true }).filter((e) => !e.name.startsWith("."));
  return {
    dirs: sortNames(entries.filter((e) => e.isDirectory()).map((e) => e.name)),
    files: sortNames(entries.filter((e) => e.isFile() && !/\.(import|uid)$/.test(e.name)).map((e) => e.name)),
  };
}

/**
 * Case-insensitive, then by code point: the order of the plugin
 * (String.nocasecmp_to) and of the editor file system. Both compare
 * upper-cased text, so "_" sorts after letters ("fireflies" before
 * "fire_trail") and "." before them.
 */
export function sortNames(names: string[]): string[] {
  return [...names].sort((a, b) => {
    const la = a.toUpperCase();
    const lb = b.toUpperCase();
    if (la !== lb) return la < lb ? -1 : 1;
    return a < b ? -1 : a > b ? 1 : 0;
  });
}

/** Resource type the editor records for the addon's file kinds. */
export function addonFileType(name: string): string {
  if (name.endsWith(".gd")) return "GDScript";
  if (name.endsWith(".cfg")) return "TextFile";
  if (name.endsWith(".gdshader")) return "Shader";
  if (name.endsWith(".json")) return "JSON";
  return "";
}

/** Every addon file below a folder, as res:// paths. */
export function addonFiles(): string[] {
  const out: string[] = [];
  const walk = (rel: string): void => {
    const listing = addonListing(rel);
    for (const f of listing.files) out.push(`res://addons/godot_mcp_max/${rel ? `${rel}/` : ""}${f}`);
    for (const d of listing.dirs) walk(rel ? `${rel}/${d}` : d);
  };
  walk("");
  return out;
}
