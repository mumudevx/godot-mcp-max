import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, startEditor, type GodotEditor } from "../helpers/godot.js";
import { RawClient } from "../helpers/raw-client.js";

let editor: GodotEditor;
let endpoint: Endpoint;

beforeAll(async () => {
  editor = await startEditor();
  endpoint = editor.endpoint as Endpoint;
});

afterAll(async () => {
  try {
    await expectNoUnexpectedErrors(endpoint);
  } finally {
    await editor?.stop();
    assertNoEditorsLeft();
  }
});

describe("concurrency", () => {
  it("ten concurrent internal.sleep calls of different lengths all return with the right ids", async () => {
    const client = await RawClient.authenticated(endpoint.port, endpoint.token);
    try {
      const seconds = [0.5, 0.05, 0.35, 0.2, 0.45, 0.1, 0.3, 0.0, 0.4, 0.15];
      const started = Date.now();
      seconds.forEach((s, i) => client.sendJson({ id: 100 + i, method: "internal.sleep", params: { seconds: s } }));
      const replies = await Promise.all(seconds.map((_, i) => client.waitFor((m) => (m as { id?: unknown }).id === 100 + i)));
      const elapsed = Date.now() - started;
      replies.forEach((reply, i) => expect(reply).toEqual({ id: 100 + i, ok: true, result: { slept: seconds[i] } }));
      // They overlapped: far less than the 2.5 s they would take one by one.
      expect(elapsed).toBeLessThan(1_500);
      // Responses arrive in order of completion, not of sending.
      const order = client.messages.map((m) => (m as { id?: number }).id).filter((id) => id !== undefined);
      const byLength = [...seconds.keys()].sort((a, b) => (seconds[a] as number) - (seconds[b] as number)).map((i) => 100 + i);
      expect(order).toEqual(byLength);
    } finally {
      client.close();
    }
  });

  it("serves two clients at once", async () => {
    const a = new EditorClient({ locateProject: () => editor.projectDir });
    const b = new EditorClient({ locateProject: () => editor.projectDir });
    try {
      const started = Date.now();
      const [ra, rb, ia, ib] = await Promise.all([
        a.call<{ slept: number }>("internal.sleep", { seconds: 0.4 }),
        b.call<{ slept: number }>("internal.sleep", { seconds: 0.3 }),
        a.call<{ value: string }>("internal.echo", { value: "from a" }),
        b.call<{ value: string }>("internal.echo", { value: "from b" }),
      ]);
      expect(Date.now() - started).toBeLessThan(1_500);
      expect([ra.slept, rb.slept, ia.value, ib.value]).toEqual([0.4, 0.3, "from a", "from b"]);
      a.close();
      // Closing one client leaves the other working.
      await expect(b.call("internal.echo", { value: 1 })).resolves.toEqual({ value: 1 });
    } finally {
      a.close();
      b.close();
    }
  });

  it("the editor answers WebSocket pings, so a short pong timeout does not drop the connection", async () => {
    const client = new EditorClient({ locateProject: () => editor.projectDir, pingIntervalMs: 100, pongTimeoutMs: 400 });
    try {
      await client.connect();
      await new Promise((r) => setTimeout(r, 1_500));
      expect(client.connected).toBe(true);
      await expect(client.call("internal.echo", { value: "alive" })).resolves.toEqual({ value: "alive" });
    } finally {
      client.close();
    }
  });
});
