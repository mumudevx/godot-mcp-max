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
      seconds.forEach((s, i) => client.sendJson({ id: 100 + i, method: "internal.sleep", params: { seconds: s } }));
      const replies = await Promise.all(seconds.map((_, i) => client.waitFor((m) => (m as { id?: unknown }).id === 100 + i)));
      replies.forEach((reply, i) => expect(reply).toEqual({ id: 100 + i, ok: true, result: { slept: seconds[i] } }));
      // Responses arrive in order of completion, not of sending (which also
      // shows that they overlapped; the wall time does not, on a loaded
      // machine). Timers are
      // checked once per frame, so two that end less than a frame apart may
      // come back in either order (a loaded machine has frames of 50 ms and
      // more); calls at least 0.2 s apart keep their order.
      const order = client.messages.map((m) => (m as { id?: number }).id).filter((id): id is number => id !== undefined);
      expect([...order].sort()).toEqual(seconds.map((_, i) => 100 + i));
      for (let a = 0; a < order.length; a++) {
        for (let b = a + 1; b < order.length; b++) {
          const [first, later] = [seconds[(order[a] as number) - 100] as number, seconds[(order[b] as number) - 100] as number];
          expect(first - later, `id ${order[a]} (${first} s) came before id ${order[b]} (${later} s)`).toBeLessThan(0.2);
        }
      }
    } finally {
      client.close();
    }
  });

  it("serves two clients at once", async () => {
    const a = new EditorClient({ locateProject: () => editor.projectDir });
    const b = new EditorClient({ locateProject: () => editor.projectDir });
    try {
      // Each reply notes when it came. The echoes come back while both
      // sleeps still run, whatever the speed of the machine.
      const done: string[] = [];
      const note = <T>(label: string, p: Promise<T>): Promise<T> => p.then((v) => (done.push(label), v));
      const [ra, rb, ia, ib] = await Promise.all([
        note("sleep a", a.call<{ slept: number }>("internal.sleep", { seconds: 1.5 })),
        note("sleep b", b.call<{ slept: number }>("internal.sleep", { seconds: 1.0 })),
        note("echo a", a.call<{ value: string }>("internal.echo", { value: "from a" })),
        note("echo b", b.call<{ value: string }>("internal.echo", { value: "from b" })),
      ]);
      expect([ra.slept, rb.slept, ia.value, ib.value]).toEqual([1.5, 1.0, "from a", "from b"]);
      expect(done.slice(2)).toEqual(["sleep b", "sleep a"]);
      expect([...done.slice(0, 2)].sort()).toEqual(["echo a", "echo b"]);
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
