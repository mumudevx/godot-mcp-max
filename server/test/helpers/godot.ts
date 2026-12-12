import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { endpointPath, type Endpoint } from "../../src/bridge/discovery.js";
import { ADDON_DIR, FIXTURE_PROJECT, HOME_PREFIX, TEMP_PREFIX } from "./paths.js";
import { isAlive, processesInProject, recordExit, recordProject, recordStart } from "./pid-registry.js";
import { WINDOWED_EDITOR_ARGS } from "./windowed.js";

export const GODOT_BIN = process.env.GODOT_BIN || "godot";

const IMPORT_TIMEOUT_MS = 120_000;
/** How often createTestProject runs an import that crashed (see there). */
const IMPORT_ATTEMPTS = 5;
const ENDPOINT_TIMEOUT_MS = 60_000;
const KILL_ESCALATION_MS = 5_000;

/** Pids started by this worker that have not been seen to exit. */
const liveInThisWorker = new Set<number>();
/** Game processes started by editors of this worker (not our children). */
const gamesInThisWorker = new Set<number>();
/**
 * Processes found running inside a test project when its editor stopped,
 * which no helper started or followed (see GodotEditor.stop). The file that
 * left them fails in assertNoEditorsLeft().
 */
const strayInThisWorker = new Set<number>();

/**
 * The home folder every Godot process of this test run gets, so editors,
 * imports and probes never read or write the developer's editor settings,
 * caches or app_userdata. The global setup creates one per run and removes it
 * in teardown; a file run without the global setup gets one per process,
 * removed when the process exits.
 */
export function testHome(): string {
  const shared = process.env.GODOT_MCP_MAX_TEST_HOME;
  if (shared) {
    fs.mkdirSync(shared, { recursive: true });
    return shared;
  }
  if (ownHome === null) {
    ownHome = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), HOME_PREFIX)));
    const created = ownHome;
    process.once("exit", () => fs.rmSync(created, { recursive: true, force: true }));
  }
  return ownHome;
}

let ownHome: string | null = null;

/**
 * The environment for a Godot process: the caller's environment with the
 * home folder (and the variables Godot prefers over it) moved into
 * testHome(). macOS and Linux derive the editor's config, data and cache
 * folders from HOME (Linux from XDG_* first); Windows uses APPDATA and
 * LOCALAPPDATA, which are set here but not tested.
 */
export function godotEnv(extra: NodeJS.ProcessEnv = {}): NodeJS.ProcessEnv {
  const home = testHome();
  const env: NodeJS.ProcessEnv = { ...process.env, ...extra, HOME: home };
  env.XDG_CONFIG_HOME = path.join(home, ".config");
  env.XDG_DATA_HOME = path.join(home, ".local", "share");
  env.XDG_CACHE_HOME = path.join(home, ".cache");
  if (process.platform === "win32") {
    env.USERPROFILE = home;
    env.APPDATA = path.join(home, "AppData", "Roaming");
    env.LOCALAPPDATA = path.join(home, "AppData", "Local");
  }
  return env;
}

export interface CreateProjectOptions {
  /** Edit the copied project before it is imported. */
  mutate?: (projectDir: string) => void;
}

/**
 * Copies the fixture project to a new temp folder, copies the addon into it,
 * and runs one headless import. Returns the real (symlink-free) path.
 */
export async function createTestProject(options: CreateProjectOptions = {}): Promise<string> {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), TEMP_PREFIX)));
  recordProject(dir);
  fs.cpSync(FIXTURE_PROJECT, dir, { recursive: true });
  fs.cpSync(ADDON_DIR, path.join(dir, "addons", "godot_mcp_max"), { recursive: true });
  options.mutate?.(dir);
  const importArgs = ["--headless", "--path", dir, "--import"];
  let result = await runGodot(importArgs, { timeoutMs: IMPORT_TIMEOUT_MS, projectDir: dir });
  // The import ended on a signal: Godot 4.5 on macOS aborts now and then when
  // an editor process quits ("Pure virtual function called" in the iOS export
  // platform's device poll thread), most often on a loaded machine. Again,
  // a few times.
  // On a heavily loaded machine that abort came at the end of every one of
  // five imports of the same project in a row: the poll thread is slow then,
  // so it is still running when the editor quits. The abort comes after the
  // import has finished and saved its caches, so an import that ended so and
  // left them is used.
  for (let attempt = 1; result.code === null && attempt < IMPORT_ATTEMPTS; attempt++) {
    if (abortedAfterImport(dir, result)) break;
    console.warn(`godot --import of ${dir} ended on signal ${result.signal ?? "unknown"}; running it again.`);
    result = await runGodot(importArgs, { timeoutMs: IMPORT_TIMEOUT_MS, projectDir: dir });
  }
  if (abortedAfterImport(dir, result)) {
    console.warn(`godot --import of ${dir} aborted while quitting (Godot 4.5 iOS export poll thread), after the import; using it.`);
    return dir;
  }
  if (result.code !== 0) {
    throw new Error(`godot --import failed with code ${result.code} (signal ${result.signal ?? "none"}):\n${result.output}`);
  }
  return dir;
}

/**
 * True when an import ended with the abort of Godot 4.5's iOS export poll
 * thread ("Pure virtual function called!") after it had finished: the editor
 * writes its file system cache and UID cache at the end of the import scan,
 * before it quits.
 */
function abortedAfterImport(dir: string, result: RunResult): boolean {
  if (result.code !== null || !result.output.includes("Pure virtual function called")) return false;
  const editorDir = path.join(dir, ".godot", "editor");
  const hasFsCache = fs.existsSync(editorDir) && fs.readdirSync(editorDir).some((name) => /^filesystem_cache\d+$/.test(name));
  return hasFsCache && fs.existsSync(path.join(dir, ".godot", "uid_cache.bin"));
}

export function removeTestProject(dir: string): void {
  if (!path.basename(dir).startsWith(TEMP_PREFIX)) {
    throw new Error(`Refusing to remove ${dir}: not a test project folder.`);
  }
  fs.rmSync(dir, { recursive: true, force: true });
}

export interface RunResult {
  code: number | null;
  /** The signal that ended the process, when `code` is null. */
  signal?: NodeJS.Signals | null;
  output: string;
}

/** Runs Godot to completion (import, --script runs). Ends it by pid on timeout. */
export async function runGodot(
  args: string[],
  options: { timeoutMs?: number; projectDir: string; env?: NodeJS.ProcessEnv; cwd?: string },
): Promise<RunResult> {
  const child = spawn(GODOT_BIN, args, {
    env: godotEnv(options.env),
    stdio: ["ignore", "pipe", "pipe"],
    ...(options.cwd ? { cwd: options.cwd } : {}),
  });
  const pid = track(child, options.projectDir);
  let output = "";
  child.stdout?.on("data", (d: Buffer) => (output += d.toString()));
  child.stderr?.on("data", (d: Buffer) => (output += d.toString()));
  let signal: NodeJS.Signals | null = null;
  const exited = new Promise<number | null>((resolve) =>
    child.once("exit", (code, sig) => {
      signal = sig;
      resolve(code);
    }),
  );
  const timeoutMs = options.timeoutMs ?? IMPORT_TIMEOUT_MS;
  const winner = await Promise.race([exited, sleep(timeoutMs).then(() => "timeout" as const)]);
  if (winner === "timeout") {
    await endByPid(pid, exited);
    throw new Error(`godot ${args.join(" ")} did not finish within ${timeoutMs} ms:\n${output}`);
  }
  return { code: winner, signal, output };
}

function track(child: ChildProcess, projectDir: string): number {
  const pid = child.pid;
  if (pid === undefined) throw new Error(`Could not start ${GODOT_BIN}. Set GODOT_BIN to the Godot executable.`);
  recordStart(pid, projectDir);
  liveInThisWorker.add(pid);
  child.once("exit", () => {
    liveInThisWorker.delete(pid);
    recordExit(pid);
  });
  return pid;
}

/**
 * Pids of game processes an editor started: the editor passes
 * "--editor-pid <pid>" on the game's command line. Matched by that pid, never
 * by process name.
 */
export function gameProcessesOf(editorPid: number): number[] {
  let listing = "";
  try {
    listing = execFileSync("ps", ["-axo", "pid=,command="], { encoding: "utf8" });
  } catch {
    return [];
  }
  const marker = `--editor-pid ${editorPid}`;
  const out: number[] = [];
  for (const line of listing.split("\n")) {
    const match = /^\s*(\d+)\s+(.*)$/.exec(line);
    if (!match) continue;
    const command = match[2] as string;
    if (command.includes(marker) && (command.endsWith(marker) || command.includes(`${marker} `))) out.push(Number(match[1]));
  }
  return out;
}

/** Records a game process so the suite checks that it ends. */
export function trackGame(pid: number, projectDir: string): void {
  if (gamesInThisWorker.has(pid)) return;
  gamesInThisWorker.add(pid);
  recordStart(pid, projectDir);
}

/** Ends tracked game processes that are still alive (SIGKILL by pid) and waits for them. */
async function endGames(pids: number[]): Promise<void> {
  for (const pid of pids) {
    if (isAlive(pid)) {
      try {
        process.kill(pid, "SIGKILL");
      } catch {
        // Already gone.
      }
    }
  }
  const deadline = Date.now() + KILL_ESCALATION_MS;
  while (pids.some(isAlive) && Date.now() < deadline) await sleep(50);
  for (const pid of pids) {
    if (!isAlive(pid)) {
      if (gamesInThisWorker.delete(pid)) recordExit(pid);
    }
  }
}

/** SIGTERM by pid, then SIGKILL after KILL_ESCALATION_MS. Never by name. */
async function endByPid(pid: number, exited: Promise<unknown>): Promise<void> {
  if (!liveInThisWorker.has(pid)) return;
  try {
    process.kill(pid, "SIGTERM");
  } catch {
    // Already gone.
  }
  const done = await Promise.race([exited.then(() => true), sleep(KILL_ESCALATION_MS).then(() => false)]);
  if (!done) {
    try {
      process.kill(pid, "SIGKILL");
    } catch {
      // Already gone.
    }
    await exited;
  }
}

export interface StartEditorOptions {
  /** Reuse an existing test project; by default a fresh one is created. */
  projectDir?: string;
  /** Remove projectDir on stop() even though the caller created it. */
  removeProjectOnStop?: boolean;
  /** Default true. Windowed editors are for later milestones. */
  headless?: boolean;
  /** Set GODOT_MCP_MAX_TEST=1 (default true). */
  testMode?: boolean;
  env?: NodeJS.ProcessEnv;
  /** Wait for the endpoint file (default true). */
  waitForEndpoint?: boolean;
  timeoutMs?: number;
  /**
   * Port of the editor's GDScript language server. By default every test
   * editor gets a free port of its own (--lsp-port), so parallel editors do
   * not share one server and none talks to a developer's own editor on the
   * default port 6005. false starts the editor without --lsp-port.
   */
  lspPort?: number | false;
}

/** A TCP port that is free on 127.0.0.1 right now. */
export async function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      const port = typeof address === "object" && address ? address.port : 0;
      server.close(() => resolve(port));
    });
  });
}

/**
 * Tracks a Godot process that is not a child of this worker (an editor that
 * restarted itself): records it in the pid registry and resolves when it is
 * gone. Polls by pid.
 */
function adopt(pid: number, projectDir: string): Promise<number | null> {
  recordStart(pid, projectDir);
  liveInThisWorker.add(pid);
  return new Promise((resolve) => {
    const timer = setInterval(() => {
      if (isAlive(pid)) return;
      clearInterval(timer);
      liveInThisWorker.delete(pid);
      recordExit(pid);
      resolve(null);
    }, 100);
  });
}

export class GodotEditor {
  private outputText = "";
  private currentPid: number;
  private exitedPromise: Promise<number | null>;
  /** Pids this editor had before it restarted itself. */
  readonly previousPids: number[] = [];
  endpoint: Endpoint | null = null;

  constructor(
    readonly child: ChildProcess,
    pid: number,
    readonly projectDir: string,
    /** True when the helper created the project and should delete it. */
    readonly ownsProject: boolean,
  ) {
    this.currentPid = pid;
    // A restarted editor inherits these pipes, so its output lands here too.
    child.stdout?.on("data", (d: Buffer) => (this.outputText += d.toString()));
    child.stderr?.on("data", (d: Buffer) => (this.outputText += d.toString()));
    this.exitedPromise = new Promise((resolve) => {
      if (child.exitCode !== null) resolve(child.exitCode);
      else child.once("exit", (code) => resolve(code));
    });
  }

  /** The pid of the editor process: after a restart, the new process. */
  get pid(): number {
    return this.currentPid;
  }

  /** Resolves when the current editor process has exited. */
  get exited(): Promise<number | null> {
    return this.exitedPromise;
  }

  /**
   * Follows the editor after it restarted itself as process newPid: waits
   * for the old process to exit, tracks the new one (pid registry, stop())
   * and waits for its endpoint file.
   */
  async followRestart(newPid: number, timeoutMs: number = ENDPOINT_TIMEOUT_MS): Promise<Endpoint> {
    if (newPid === this.currentPid) throw new Error(`The editor still has pid ${newPid}; it did not restart.`);
    const old = this.exitedPromise;
    this.previousPids.push(this.currentPid);
    this.currentPid = newPid;
    this.exitedPromise = adopt(newPid, this.projectDir);
    const oldGone = await Promise.race([old.then(() => true), sleep(KILL_ESCALATION_MS * 2).then(() => false)]);
    if (!oldGone) throw new Error(`The old editor process ${this.previousPids.at(-1)} did not exit after the restart.`);
    return this.waitForEndpoint(timeoutMs);
  }

  /** Everything the editor printed so far. */
  get output(): string {
    return this.outputText;
  }

  get running(): boolean {
    return liveInThisWorker.has(this.pid);
  }

  /** Waits until the endpoint file names this editor's pid. */
  async waitForEndpoint(timeoutMs: number = ENDPOINT_TIMEOUT_MS): Promise<Endpoint> {
    const file = endpointPath(this.projectDir);
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (!this.running) {
        throw new Error(`The editor (pid ${this.pid}) exited before writing ${file}. Output:\n${this.output}`);
      }
      try {
        const endpoint = JSON.parse(fs.readFileSync(file, "utf8")) as Endpoint;
        if (endpoint.pid === this.pid) {
          this.endpoint = endpoint;
          return endpoint;
        }
      } catch {
        // Not there yet, or half written by an older run.
      }
      await sleep(100);
    }
    throw new Error(`Timed out after ${timeoutMs} ms waiting for ${file} from pid ${this.pid}. Output:\n${this.output}`);
  }

  /** Waits until the editor's output contains the text. */
  async waitForOutput(text: string | RegExp, timeoutMs = 30_000): Promise<void> {
    const deadline = Date.now() + timeoutMs;
    const matches = (): boolean => (typeof text === "string" ? this.output.includes(text) : text.test(this.output));
    while (Date.now() < deadline) {
      if (matches()) return;
      if (!this.running) break;
      await sleep(100);
    }
    if (!matches()) throw new Error(`Editor output never contained ${String(text)}. Output:\n${this.output}`);
  }

  /** Ends the process abruptly (SIGKILL), like a crash. Keeps the project. */
  async crash(): Promise<void> {
    if (this.running) {
      try {
        process.kill(this.pid, "SIGKILL");
      } catch {
        // Already gone.
      }
    }
    await this.exited;
  }

  /**
   * Ends the editor by pid (SIGTERM, SIGKILL after 5 s), waits for it to exit,
   * and removes the project if the helper created it.
   */
  async stop(options: { keepProject?: boolean } = {}): Promise<void> {
    const games = gameProcessesOf(this.pid);
    for (const pid of games) trackGame(pid, this.projectDir);
    await endByPid(this.pid, this.exited);
    await this.exited;
    // A game outlives its editor; end the ones this editor started.
    await endGames([...new Set([...games, ...gameProcessesOf(this.pid)])]);
    // Anything else still running inside this project was started by this
    // editor on its own (an editor that restarted itself and was not
    // followed, a documentation dump): end it too, by pid, and record it so
    // the file's assertNoEditorsLeft() reports it.
    // Editors of this worker that still run in the same project (a test may
    // start a second editor there) and their games are not strays: their own
    // stop() ends them.
    const tracked = new Set<number>([...liveInThisWorker, ...gamesInThisWorker]);
    for (const pid of liveInThisWorker) for (const game of gameProcessesOf(pid)) tracked.add(game);
    const strays = processesInProject(this.projectDir).filter((pid) => !tracked.has(pid));
    for (const pid of strays) {
      recordStart(pid, this.projectDir);
      strayInThisWorker.add(pid);
    }
    await endGames(strays);
    for (const pid of strays) if (!isAlive(pid)) recordExit(pid);
    if (this.ownsProject && !options.keepProject) removeTestProject(this.projectDir);
  }
}

/** Starts `godot --headless --editor --path <project>` and waits for its endpoint file. */
export async function startEditor(options: StartEditorOptions = {}): Promise<GodotEditor> {
  const ownsProject = options.projectDir === undefined || options.removeProjectOnStop === true;
  const projectDir = options.projectDir ?? (await createTestProject());
  const args = [...(options.headless === false ? WINDOWED_EDITOR_ARGS : ["--headless"]), "--editor", "--path", projectDir];
  if (options.lspPort !== false) args.push("--lsp-port", String(options.lspPort ?? (await freePort())));
  const env: NodeJS.ProcessEnv = godotEnv(options.env);
  if (options.testMode !== false) env.GODOT_MCP_MAX_TEST = "1";
  else delete env.GODOT_MCP_MAX_TEST;
  const child = spawn(GODOT_BIN, args, { env, stdio: ["ignore", "pipe", "pipe"] });
  const pid = track(child, projectDir);
  const editor = new GodotEditor(child, pid, projectDir, ownsProject);
  if (options.waitForEndpoint !== false) {
    try {
      await editor.waitForEndpoint(options.timeoutMs);
    } catch (err) {
      await editor.stop();
      throw err;
    }
  }
  return editor;
}

/** Throws if any Godot process started by this worker is still running. */
export function assertNoEditorsLeft(): void {
  const alive = [...liveInThisWorker, ...gamesInThisWorker].filter(isAlive);
  const strays = [...strayInThisWorker];
  strayInThisWorker.clear();
  if (alive.length > 0) {
    throw new Error(`Godot processes still running after the test file: ${alive.join(", ")}`);
  }
  if (strays.length > 0) {
    throw new Error(
      `Godot processes nobody followed were running inside a test project when its editor stopped (ended now): ${strays.join(", ")}. ` +
        "An editor that restarts itself must be followed with followRestart().",
    );
  }
}
