import { setTimeout as sleep } from "node:timers/promises";
import { afterEach, describe, expect, it } from "vitest";
import { EditorClient, type EditorClientOptions } from "../../src/bridge/editor-client.js";
import { GodotError } from "../../src/bridge/errors.js";
import { FakeEditor, type FakeEditorOptions } from "../helpers/fake-editor.js";

const cleanups: Array<() => Promise<void> | void> = [];

afterEach(async () => {
  while (cleanups.length > 0) await cleanups.pop()?.();
});

async function setup(
  fakeOptions: FakeEditorOptions = {},
  clientOptions: Partial<EditorClientOptions> = {},
): Promise<{ fake: FakeEditor; client: EditorClient }> {
  const fake = await FakeEditor.start(fakeOptions);
  const client = new EditorClient({ locateProject: () => fake.projectDir, ...clientOptions });
  cleanups.push(() => fake.dispose());
  cleanups.push(() => client.close());
  return { fake, client };
}

async function rejection(promise: Promise<unknown>): Promise<GodotError> {
  try {
    await promise;
  } catch (err) {
    expect(err).toBeInstanceOf(GodotError);
    return err as GodotError;
  }
  throw new Error("expected the promise to reject");
}

describe("handshake", () => {
  it("connects lazily and returns the hello_ok fields", async () => {
    const { fake, client } = await setup();
    expect(fake.helloCount).toBe(0);
    expect(client.connected).toBe(false);
    const hello = await client.connect();
    expect(hello).toEqual({
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: "4.7.2-stable",
      project_path: fake.projectDir,
      headless: true,
    });
    expect(client.connected).toBe(true);
    expect(fake.helloCount).toBe(1);
  });

  it("reports unauthorized when the token is wrong", async () => {
    const { fake, client } = await setup();
    fake.writeEndpoint({ token: "0".repeat(64) });
    const err = await rejection(client.connect());
    expect(err.code).toBe("unauthorized");
    expect(err.hint).toBeTruthy();
    expect(client.connected).toBe(false);
  });

  it("reports protocol_mismatch", async () => {
    const { client } = await setup({ protocol: 2 });
    const err = await rejection(client.connect());
    expect(err.code).toBe("protocol_mismatch");
  });

  it("gives up on a server that never answers hello", async () => {
    const { client } = await setup({ silent: true }, { handshakeTimeoutMs: 300 });
    const started = Date.now();
    const err = await rejection(client.connect());
    expect(err.code).toBe("handshake_failed");
    expect(Date.now() - started).toBeLessThan(2_000);
  });

  it("reports endpoint_missing and connection_refused distinctly", async () => {
    const { fake, client } = await setup();
    fake.removeEndpoint();
    expect((await rejection(client.connect())).code).toBe("endpoint_missing");
    await fake.stopListening();
    fake.writeEndpoint();
    const refused = await rejection(client.connect());
    expect(refused.code).toBe("connection_refused");
    expect(refused.message).toContain("stale");
  });

  it("reports project_not_found from the locator", async () => {
    const client = new EditorClient({
      locateProject: () => {
        throw new GodotError("project_not_found", "no project");
      },
    });
    expect((await rejection(client.connect())).code).toBe("project_not_found");
  });
});

describe("requests", () => {
  it("resolves with the result", async () => {
    const { fake, client } = await setup();
    fake.on("echo", (params) => ({ result: { value: params.value } }));
    await expect(client.call("echo", { value: [1, "two", { three: 3 }] })).resolves.toEqual({
      value: [1, "two", { three: 3 }],
    });
    expect(fake.requests).toHaveLength(1);
    expect(fake.requests[0]?.params).toEqual({ value: [1, "two", { three: 3 }] });
  });

  it("maps an editor error to code, message, hint and data", async () => {
    const { fake, client } = await setup();
    fake.on("broken", () => ({
      error: { code: "not_found", message: "Node not found: /root/X", hint: "Did you mean /root/Main?", data: { nearest: ["/root/Main"] } },
    }));
    const err = await rejection(client.call("broken"));
    expect(err.code).toBe("not_found");
    expect(err.message).toBe("Node not found: /root/X");
    expect(err.hint).toBe("Did you mean /root/Main?");
    expect(err.data).toEqual({ nearest: ["/root/Main"] });
  });

  it("times out, then ignores the late reply", async () => {
    const { fake, client } = await setup();
    fake.on("slow", async () => {
      await sleep(400);
      return { result: { late: true } };
    });
    fake.on("fast", () => ({ result: { fast: true } }));
    const started = Date.now();
    const err = await rejection(client.call("slow", {}, { timeoutMs: 100 }));
    expect(err.code).toBe("timeout");
    expect(Date.now() - started).toBeLessThan(350);
    expect(client.pendingCount).toBe(0);
    await sleep(500); // the late reply arrives now and must be dropped quietly
    expect(client.connected).toBe(true);
    await expect(client.call("fast")).resolves.toEqual({ fast: true });
  });

  it("uses the default timeout from the options", async () => {
    const { fake, client } = await setup({}, { requestTimeoutMs: 150 });
    fake.on("never", () => ({ noReply: true }));
    expect((await rejection(client.call("never"))).code).toBe("timeout");
  });

  it("matches concurrent responses by id", async () => {
    const { fake, client } = await setup();
    fake.on("delay", async (params) => {
      await sleep(Number(params.ms));
      return { result: { ms: params.ms } };
    });
    const delays = [120, 10, 80, 40, 0, 60, 100, 20, 90, 30];
    const results = await Promise.all(delays.map((ms) => client.call<{ ms: number }>("delay", { ms })));
    expect(results.map((r) => r.ms)).toEqual(delays);
  });
});

describe("dropped connection", () => {
  it("rejects all pending requests at once", async () => {
    const { fake, client } = await setup();
    fake.on("never", () => ({ noReply: true }));
    await client.connect();
    const pending = [client.call("never"), client.call("never"), client.call("never")];
    await sleep(50);
    expect(client.pendingCount).toBe(3);
    const started = Date.now();
    fake.dropConnections();
    const errors = await Promise.all(pending.map((p) => rejection(p)));
    expect(Date.now() - started).toBeLessThan(1_000);
    for (const err of errors) {
      expect(err.code).toBe("disconnected");
      expect(err.message).toContain("disconnected");
    }
    expect(client.connected).toBe(false);
  });

  it("reconnects on the next call and re-reads the endpoint file (new port and token)", async () => {
    const { fake, client } = await setup();
    await client.connect();
    const firstPort = fake.port;
    const firstToken = fake.token;
    await fake.stopListening();
    await sleep(50);
    expect(client.connected).toBe(false);
    await fake.listen();
    expect(fake.port).not.toBe(firstPort);
    expect(fake.token).not.toBe(firstToken);
    await expect(client.call("get_project_info")).resolves.toMatchObject({ name: "Fake" });
    expect(fake.helloCount).toBe(2);
  });

  it("drops a connection whose pongs stop", async () => {
    const { fake, client } = await setup({}, { pingIntervalMs: 50, pongTimeoutMs: 200 });
    fake.on("never", () => ({ noReply: true }));
    await client.connect();
    // Stop the fake from answering pings by pausing its sockets.
    for (const ws of fake.sockets) (ws as unknown as { _socket: { pause(): void } })._socket.pause();
    const err = await rejection(client.call("never", {}, { timeoutMs: 5_000 }));
    expect(err.code).toBe("disconnected");
    expect(err.message).toContain("pings");
  });
});
