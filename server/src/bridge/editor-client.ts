import WebSocket from "ws";
import { PROTOCOL_VERSION, SERVER_NAME, SERVER_VERSION } from "../config.js";
import { endpointPath, readEndpoint, type Endpoint } from "./discovery.js";
import { GodotError } from "./errors.js";

/** The fields of the plugin's hello_ok reply. */
export interface HelloInfo {
  protocol: number;
  plugin_version: string;
  godot_version: string;
  project_path: string;
  headless: boolean;
  /** OS.get_executable_path() of the editor (plugins from M8 on). */
  executable?: string;
}

export interface EditorClientOptions {
  /** Returns the project folder. Called on every connection attempt. */
  locateProject: () => string;
  /** Default per-request timeout. */
  requestTimeoutMs?: number;
  /** Time allowed for the WebSocket upgrade plus hello exchange. */
  handshakeTimeoutMs?: number;
  /** How often to send a WebSocket ping. */
  pingIntervalMs?: number;
  /** A connection with no pong for this long is considered dead. */
  pongTimeoutMs?: number;
  clientName?: string;
  clientVersion?: string;
  /** Diagnostics sink. Must not write to stdout. */
  log?: (message: string) => void;
}

export interface CallOptions {
  timeoutMs?: number;
}

export interface ConnectOptions {
  /** Upper bound for this connection attempt (handshake included). */
  timeoutMs?: number;
}

interface PendingRequest {
  method: string;
  resolve: (value: unknown) => void;
  reject: (reason: GodotError) => void;
  timer: NodeJS.Timeout;
}

interface Session {
  ws: WebSocket;
  hello: HelloInfo;
  endpoint: Endpoint;
  pending: Map<number, PendingRequest>;
  pingTimer: NodeJS.Timeout | undefined;
  lastPongAt: number;
  closed: boolean;
}

const DEFAULTS = {
  requestTimeoutMs: 30_000,
  handshakeTimeoutMs: 5_000,
  pingIntervalMs: 10_000,
  pongTimeoutMs: 30_000,
};

/**
 * WebSocket client for the editor plugin. Connects lazily, authenticates with
 * the token from the endpoint file, matches responses to requests by id and
 * reconnects on the next call after the socket drops.
 */
export class EditorClient {
  private readonly options: Required<Omit<EditorClientOptions, "log">> & { log: (m: string) => void };
  private session: Session | null = null;
  private connecting: Promise<Session> | null = null;
  private nextId = 1;

  constructor(options: EditorClientOptions) {
    this.options = {
      requestTimeoutMs: options.requestTimeoutMs ?? DEFAULTS.requestTimeoutMs,
      handshakeTimeoutMs: options.handshakeTimeoutMs ?? DEFAULTS.handshakeTimeoutMs,
      pingIntervalMs: options.pingIntervalMs ?? DEFAULTS.pingIntervalMs,
      pongTimeoutMs: options.pongTimeoutMs ?? DEFAULTS.pongTimeoutMs,
      clientName: options.clientName ?? SERVER_NAME,
      clientVersion: options.clientVersion ?? SERVER_VERSION,
      locateProject: options.locateProject,
      log: options.log ?? (() => {}),
    };
  }

  /** True while an authenticated connection is open. */
  get connected(): boolean {
    return this.session !== null && !this.session.closed;
  }

  /** hello_ok fields of the current connection, or null. */
  get hello(): HelloInfo | null {
    return this.connected ? (this.session as Session).hello : null;
  }

  /** The project folder the client connects to (may throw project_not_found). */
  projectDir(): string {
    return this.options.locateProject();
  }

  /** Number of requests waiting for a response. */
  get pendingCount(): number {
    return this.session?.pending.size ?? 0;
  }

  /**
   * Returns the open connection, or opens one: locate the project, read the
   * endpoint file, connect, send hello and wait for hello_ok.
   */
  async connect(options: ConnectOptions = {}): Promise<HelloInfo> {
    const session = await this.ensureSession(options);
    return session.hello;
  }

  /** Sends one request and resolves with its result. */
  async call<T = unknown>(method: string, params: Record<string, unknown> = {}, options: CallOptions = {}): Promise<T> {
    const session = await this.ensureSession({});
    const timeoutMs = options.timeoutMs ?? this.options.requestTimeoutMs;
    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        if (session.pending.delete(id)) {
          reject(
            new GodotError(
              "timeout",
              `The editor did not answer ${method} within ${timeoutMs / 1000} s.`,
              "The editor may be busy (importing, a modal dialog, a long operation). Retry, or raise the timeout.",
            ),
          );
        }
      }, timeoutMs);
      session.pending.set(id, {
        method,
        resolve: resolve as (value: unknown) => void,
        reject,
        timer,
      });
      session.ws.send(JSON.stringify({ id, method, params }), (err) => {
        if (err && session.pending.has(id)) {
          clearTimeout(timer);
          session.pending.delete(id);
          reject(new GodotError("disconnected", `Could not send ${method} to the editor: ${err.message}`));
        }
      });
    });
  }

  /** Closes the connection. A later call opens a new one. */
  close(): void {
    const session = this.session;
    if (session) {
      this.endSession(session, "closed", "The connection to the editor was closed by the server.");
      session.ws.close(1000, "client closing");
    }
  }

  private ensureSession(options: ConnectOptions): Promise<Session> {
    if (this.session && !this.session.closed) return Promise.resolve(this.session);
    if (!this.connecting) {
      this.connecting = this.openSession(options).finally(() => {
        this.connecting = null;
      });
    }
    return this.connecting;
  }

  private async openSession(options: ConnectOptions): Promise<Session> {
    // Both may throw GodotError (project_not_found, endpoint_missing, ...).
    const projectDir = this.options.locateProject();
    const endpoint = readEndpoint(projectDir);
    const timeoutMs = Math.max(1, Math.min(options.timeoutMs ?? this.options.handshakeTimeoutMs, this.options.handshakeTimeoutMs));
    const url = `ws://127.0.0.1:${endpoint.port}`;

    return new Promise<Session>((resolve, reject) => {
      let settled = false;
      const ws = new WebSocket(url, { perMessageDeflate: false, handshakeTimeout: timeoutMs });
      const fail = (error: GodotError): void => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        ws.removeAllListeners();
        ws.on("error", () => {});
        ws.terminate();
        reject(error);
      };
      const timer = setTimeout(() => {
        fail(
          new GodotError(
            "handshake_failed",
            `The editor at ${url} did not complete the handshake within ${timeoutMs / 1000} s.`,
            "The editor may be frozen or busy. Retry with wait_for_editor.",
          ),
        );
      }, timeoutMs);

      ws.on("error", (err: NodeJS.ErrnoException) => {
        if (err.code === "ECONNREFUSED") {
          fail(
            new GodotError(
              "connection_refused",
              `Connection refused at ${url}. The endpoint file ${endpointPath(projectDir)} is stale: the editor that wrote it (pid ${endpoint.pid}) is no longer listening.`,
              "Open the project in the Godot editor again (the plugin rewrites the file on start), then call wait_for_editor.",
            ),
          );
        } else {
          fail(new GodotError("connection_failed", `Could not connect to the editor at ${url}: ${err.message}`));
        }
      });
      ws.on("open", () => {
        ws.send(
          JSON.stringify({
            type: "hello",
            token: endpoint.token,
            client: this.options.clientName,
            client_version: this.options.clientVersion,
            protocol: PROTOCOL_VERSION,
          }),
        );
      });
      ws.on("close", (code: number, reason: Buffer) => {
        fail(
          new GodotError(
            "handshake_failed",
            `The editor closed the connection during the handshake (code ${code}${reason.length ? `, ${reason.toString()}` : ""}).`,
            "Retry with wait_for_editor. If it keeps happening, restart the editor.",
          ),
        );
      });
      ws.once("message", (data: WebSocket.RawData) => {
        let msg: Record<string, unknown>;
        try {
          msg = JSON.parse(data.toString()) as Record<string, unknown>;
        } catch {
          fail(new GodotError("handshake_failed", "The editor sent an unreadable handshake reply."));
          return;
        }
        if (msg.type === "hello_error") {
          const code = msg.code === "protocol_mismatch" ? "protocol_mismatch" : "unauthorized";
          fail(
            new GodotError(
              code,
              `The editor refused the connection: ${String(msg.message ?? code)}`,
              code === "unauthorized"
                ? "The token did not match. The endpoint file may be from an older editor run; reopen the editor and retry."
                : "The server and the editor plugin speak different protocol versions. Install matching versions of both.",
            ),
          );
          return;
        }
        if (msg.type !== "hello_ok") {
          fail(new GodotError("handshake_failed", `Unexpected handshake reply type: ${String(msg.type)}`));
          return;
        }
        if (msg.protocol !== PROTOCOL_VERSION) {
          fail(
            new GodotError(
              "protocol_mismatch",
              `The editor plugin speaks protocol ${String(msg.protocol)}, this server speaks ${PROTOCOL_VERSION}.`,
              "Install matching versions of the server and the editor plugin.",
            ),
          );
          return;
        }
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        ws.removeAllListeners();
        const session: Session = {
          ws,
          endpoint,
          hello: {
            protocol: msg.protocol as number,
            plugin_version: String(msg.plugin_version ?? ""),
            godot_version: String(msg.godot_version ?? ""),
            project_path: String(msg.project_path ?? ""),
            headless: msg.headless === true,
            ...(typeof msg.executable === "string" && msg.executable !== "" ? { executable: msg.executable } : {}),
          },
          pending: new Map(),
          pingTimer: undefined,
          lastPongAt: Date.now(),
          closed: false,
        };
        this.attach(session);
        if (session.hello.plugin_version !== SERVER_VERSION) {
          this.options.log(
            `the editor plugin is version ${session.hello.plugin_version || "unknown"}, this server is ${SERVER_VERSION}; ` +
              "install the addon of the same version (godot-mcp-max install <project> --force).",
          );
        }
        resolve(session);
      });
    });
  }

  private attach(session: Session): void {
    const { ws } = session;
    this.session = session;
    ws.on("message", (data: WebSocket.RawData) => this.onMessage(session, data));
    ws.on("pong", () => {
      session.lastPongAt = Date.now();
    });
    ws.on("error", (err: Error) => {
      this.options.log(`editor connection error: ${err.message}`);
    });
    ws.on("close", (code: number) => {
      this.endSession(session, "disconnected", `The Godot editor disconnected (close code ${code}).`);
    });
    session.pingTimer = setInterval(() => {
      if (Date.now() - session.lastPongAt > this.options.pongTimeoutMs) {
        this.options.log("no pong from the editor; dropping the connection");
        this.endSession(
          session,
          "disconnected",
          `The Godot editor stopped answering pings for ${this.options.pongTimeoutMs / 1000} s; the connection was dropped.`,
        );
        ws.terminate();
        return;
      }
      try {
        ws.ping();
      } catch {
        // The close handler deals with a socket that can no longer send.
      }
    }, this.options.pingIntervalMs);
    session.pingTimer.unref();
  }

  private onMessage(session: Session, data: WebSocket.RawData): void {
    let msg: { id?: unknown; ok?: unknown; result?: unknown; error?: { code?: unknown; message?: unknown; hint?: unknown; data?: unknown } };
    try {
      msg = JSON.parse(data.toString());
    } catch (err) {
      this.options.log(`unreadable frame from the editor: ${(err as Error).message}`);
      return;
    }
    if (typeof msg.id !== "number") {
      if (msg.ok === false) {
        this.options.log(`editor reported a protocol error: ${JSON.stringify(msg.error)}`);
      }
      return;
    }
    const pending = session.pending.get(msg.id);
    if (!pending) return; // Timed out already; a late reply is ignored.
    session.pending.delete(msg.id);
    clearTimeout(pending.timer);
    if (msg.ok === true) {
      pending.resolve(msg.result);
      return;
    }
    const e = msg.error ?? {};
    pending.reject(
      new GodotError(
        typeof e.code === "string" ? e.code : "internal",
        typeof e.message === "string" ? e.message : `The editor reported an error for ${pending.method}.`,
        typeof e.hint === "string" ? e.hint : undefined,
        e.data,
      ),
    );
  }

  private endSession(session: Session, code: "disconnected" | "closed", message: string): void {
    if (session.closed) return;
    session.closed = true;
    if (session.pingTimer) clearInterval(session.pingTimer);
    if (this.session === session) this.session = null;
    const error = new GodotError(
      "disconnected",
      message,
      code === "disconnected"
        ? "The editor quit, crashed or reloaded the plugin. Call wait_for_editor, then retry; the next call reconnects."
        : undefined,
    );
    for (const [id, pending] of session.pending) {
      clearTimeout(pending.timer);
      session.pending.delete(id);
      pending.reject(
        new GodotError(error.code, `${error.message} The request ${pending.method} did not complete.`, error.hint),
      );
    }
  }
}
