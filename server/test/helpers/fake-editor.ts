import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { WebSocketServer, type WebSocket } from "ws";
import { endpointPath } from "../../src/bridge/discovery.js";

export type FakeHandlerResult =
  | { result: Record<string, unknown> }
  | { error: { code: string; message: string; hint?: string; data?: unknown } }
  | { noReply: true };

export type FakeHandler = (params: Record<string, unknown>) => FakeHandlerResult | Promise<FakeHandlerResult>;

export interface FakeEditorOptions {
  /** Answer hello with this protocol number (default 1). */
  protocol?: number;
  /** Never answer the hello frame. */
  silent?: boolean;
  /** Accept any token (default false: the token must match). */
  acceptAnyToken?: boolean;
  godotVersion?: string;
}

export interface ReceivedRequest {
  id: unknown;
  method: string;
  params: Record<string, unknown>;
}

/**
 * An in-process WebSocket server that speaks the editor plugin's protocol.
 * It owns a temp folder with a project.godot and writes the endpoint file
 * there, like the plugin does.
 */
export class FakeEditor {
  readonly projectDir: string;
  readonly handlers = new Map<string, FakeHandler>();
  readonly requests: ReceivedRequest[] = [];
  readonly sockets = new Set<WebSocket>();
  token = "";
  port = 0;
  helloCount = 0;
  private wss: WebSocketServer | null = null;

  private constructor(
    projectDir: string,
    readonly options: FakeEditorOptions,
  ) {
    this.projectDir = projectDir;
    this.handlers.set("get_project_info", () => ({ result: { name: "Fake", project_path: this.projectDir } }));
  }

  /** Creates the temp project and starts listening. */
  static async start(options: FakeEditorOptions = {}, projectDir?: string): Promise<FakeEditor> {
    const dir = projectDir ?? fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-fake-")));
    fs.writeFileSync(path.join(dir, "project.godot"), "config_version=5\n");
    const fake = new FakeEditor(dir, options);
    await fake.listen();
    return fake;
  }

  get endpointFile(): string {
    return endpointPath(this.projectDir);
  }

  on(method: string, handler: FakeHandler): this {
    this.handlers.set(method, handler);
    return this;
  }

  /** Starts listening on a new random port with a new token and rewrites the endpoint file. */
  async listen(): Promise<void> {
    this.token = crypto.randomBytes(32).toString("hex");
    const wss = new WebSocketServer({ host: "127.0.0.1", port: 0 });
    await new Promise<void>((resolve) => wss.once("listening", () => resolve()));
    this.wss = wss;
    const address = wss.address();
    if (typeof address === "string" || address === null) throw new Error("unexpected server address");
    this.port = address.port;
    wss.on("connection", (ws) => this.onConnection(ws));
    this.writeEndpoint();
  }

  writeEndpoint(overrides: Record<string, unknown> = {}): void {
    fs.mkdirSync(path.dirname(this.endpointFile), { recursive: true });
    fs.writeFileSync(
      this.endpointFile,
      JSON.stringify({
        port: this.port,
        pid: process.pid,
        token: this.token,
        project_path: this.projectDir,
        godot_version: this.options.godotVersion ?? "4.7.2-stable",
        plugin_version: "0.1.0",
        protocol: 1,
        ...overrides,
      }),
    );
  }

  removeEndpoint(): void {
    fs.rmSync(this.endpointFile, { force: true });
  }

  private onConnection(ws: WebSocket): void {
    this.sockets.add(ws);
    ws.on("close", () => this.sockets.delete(ws));
    let authenticated = false;
    ws.on("message", async (data) => {
      const msg = JSON.parse(data.toString()) as Record<string, unknown>;
      if (!authenticated) {
        if (this.options.silent) return;
        this.helloCount++;
        if (msg.type !== "hello" || (!this.options.acceptAnyToken && msg.token !== this.token)) {
          ws.send(JSON.stringify({ type: "hello_error", code: "unauthorized", message: "Invalid token." }));
          ws.close(4001, "unauthorized");
          return;
        }
        const protocol = this.options.protocol ?? 1;
        if (msg.protocol !== protocol) {
          ws.send(JSON.stringify({ type: "hello_error", code: "protocol_mismatch", message: `Protocol ${String(msg.protocol)} is not supported.` }));
          ws.close(4002, "protocol_mismatch");
          return;
        }
        authenticated = true;
        ws.send(
          JSON.stringify({
            type: "hello_ok",
            protocol,
            plugin_version: "0.1.0",
            godot_version: this.options.godotVersion ?? "4.7.2-stable",
            project_path: this.projectDir,
            headless: true,
          }),
        );
        return;
      }
      const request: ReceivedRequest = {
        id: msg.id,
        method: String(msg.method),
        params: (msg.params as Record<string, unknown>) ?? {},
      };
      this.requests.push(request);
      const handler = this.handlers.get(request.method);
      const outcome: FakeHandlerResult = handler
        ? await handler(request.params)
        : { error: { code: "unknown_method", message: `Unknown method: ${request.method}` } };
      if ("noReply" in outcome) return;
      if (ws.readyState !== ws.OPEN) return;
      if ("result" in outcome) ws.send(JSON.stringify({ id: request.id, ok: true, result: outcome.result }));
      else ws.send(JSON.stringify({ id: request.id, ok: false, error: outcome.error }));
    });
  }

  /** Sends a raw frame to every open connection. */
  broadcast(value: unknown): void {
    for (const ws of this.sockets) ws.send(JSON.stringify(value));
  }

  /** Drops every connection without a close handshake, like a crashed editor. */
  dropConnections(): void {
    for (const ws of this.sockets) ws.terminate();
  }

  /** Stops listening and drops connections. Keeps the project folder. */
  async stopListening(): Promise<void> {
    this.dropConnections();
    const wss = this.wss;
    this.wss = null;
    if (wss) await new Promise<void>((resolve) => wss.close(() => resolve()));
  }

  /** Stops everything and removes the temp folder. */
  async dispose(): Promise<void> {
    await this.stopListening();
    fs.rmSync(this.projectDir, { recursive: true, force: true });
  }
}
