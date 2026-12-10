import WebSocket from "ws";

/**
 * A protocol-level WebSocket client for tests that need to send frames the
 * real client never sends (wrong token, requests before hello, garbage).
 */
export class RawClient {
  readonly messages: unknown[] = [];
  readonly closed: Promise<{ code: number; reason: string; atMs: number }>;
  readonly openedAt: number;
  private waiters: Array<() => void> = [];
  isClosed = false;

  private constructor(readonly ws: WebSocket) {
    this.openedAt = Date.now();
    ws.on("message", (data: WebSocket.RawData) => {
      const text = data.toString();
      let value: unknown;
      try {
        value = JSON.parse(text);
      } catch (err) {
        value = { unparseable: text, error: (err as Error).message };
      }
      this.messages.push(value);
      this.notify();
    });
    this.closed = new Promise((resolve) => {
      ws.on("close", (code: number, reason: Buffer) => {
        this.isClosed = true;
        this.notify();
        resolve({ code, reason: reason.toString(), atMs: Date.now() - this.openedAt });
      });
    });
    ws.on("error", () => {});
  }

  static async open(port: number, headers: Record<string, string> = {}): Promise<RawClient> {
    const ws = new WebSocket(`ws://127.0.0.1:${port}`, { headers, perMessageDeflate: false });
    await new Promise<void>((resolve, reject) => {
      ws.once("open", () => resolve());
      ws.once("error", reject);
    });
    return new RawClient(ws);
  }

  /** Opens a connection and completes the hello handshake. */
  static async authenticated(port: number, token: string): Promise<RawClient> {
    const client = await RawClient.open(port);
    client.sendJson({ type: "hello", token, client: "raw-test", client_version: "0", protocol: 1 });
    const reply = (await client.next()) as { type?: string };
    if (reply.type !== "hello_ok") throw new Error(`handshake failed: ${JSON.stringify(reply)}`);
    return client;
  }

  sendJson(value: unknown): void {
    this.ws.send(JSON.stringify(value));
  }

  sendText(text: string): void {
    this.ws.send(text);
  }

  private notify(): void {
    const waiters = this.waiters;
    this.waiters = [];
    for (const w of waiters) w();
  }

  private cursor = 0;

  /** Resolves with the next unread message. */
  async next(timeoutMs = 10_000): Promise<unknown> {
    const deadline = Date.now() + timeoutMs;
    while (this.cursor >= this.messages.length) {
      if (this.isClosed) throw new Error("connection closed while waiting for a message");
      const remaining = deadline - Date.now();
      if (remaining <= 0) throw new Error(`no message within ${timeoutMs} ms`);
      await new Promise<void>((resolve) => {
        const timer = setTimeout(resolve, remaining);
        this.waiters.push(() => {
          clearTimeout(timer);
          resolve();
        });
      });
    }
    return this.messages[this.cursor++];
  }

  /** Sends a request and waits for the response with the same id. */
  async request(id: number | string, method: string, params: Record<string, unknown> = {}, timeoutMs = 10_000): Promise<Record<string, unknown>> {
    this.sendJson({ id, method, params });
    return this.waitFor((m) => (m as { id?: unknown }).id === id, timeoutMs);
  }

  /** Waits for a message that satisfies the predicate (read or unread). */
  async waitFor(predicate: (m: unknown) => boolean, timeoutMs = 10_000): Promise<Record<string, unknown>> {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const found = this.messages.find(predicate);
      if (found !== undefined) return found as Record<string, unknown>;
      if (this.isClosed) throw new Error("connection closed while waiting");
      const remaining = deadline - Date.now();
      if (remaining <= 0) throw new Error(`no matching message within ${timeoutMs} ms`);
      await new Promise<void>((resolve) => {
        const timer = setTimeout(resolve, Math.min(remaining, 50));
        this.waiters.push(() => {
          clearTimeout(timer);
          resolve();
        });
      });
    }
  }

  close(): void {
    if (!this.isClosed) this.ws.close();
  }
}
