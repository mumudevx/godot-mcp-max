import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Endpoint } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors, fetchLogs } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, startEditor, type GodotEditor } from "../helpers/godot.js";
import { RawClient } from "../helpers/raw-client.js";
import { slowLimit } from "../helpers/slow.js";

let editor: GodotEditor;
let endpoint: Endpoint;

beforeAll(async () => {
  editor = await startEditor();
  endpoint = editor.endpoint as Endpoint;
});

afterAll(async () => {
  try {
    // internal.fail script_error provokes exactly this script error.
    await expectNoUnexpectedErrors(endpoint, [/Cannot call method 'call' on a null value/]);
  } finally {
    await editor?.stop();
    assertNoEditorsLeft();
  }
});

describe("authentication", () => {
  it("accepts the right token", async () => {
    const client = await RawClient.open(endpoint.port);
    client.sendJson({ type: "hello", token: endpoint.token, client: "t", client_version: "0", protocol: 1 });
    expect(await client.next()).toEqual({
      type: "hello_ok",
      protocol: 1,
      plugin_version: "0.1.0",
      godot_version: endpoint.godot_version,
      project_path: editor.projectDir,
      headless: true,
      executable: endpoint.executable,
    });
    client.close();
  });

  it("refuses a wrong token and dispatches nothing sent after it", async () => {
    const client = await RawClient.open(endpoint.port);
    const wrong = endpoint.token.replace(/^./, (c) => (c === "a" ? "b" : "a"));
    client.sendJson({ type: "hello", token: wrong, client: "t", client_version: "0", protocol: 1 });
    client.sendJson({ id: 1, method: "internal.echo", params: { value: "must not run" } });
    const closed = await client.closed;
    expect(client.messages).toEqual([
      { type: "hello_error", code: "unauthorized", message: "Invalid token." },
    ]);
    expect(closed.code).toBe(4001);
  });

  it("refuses a token of the wrong length and a missing token", async () => {
    for (const token of [endpoint.token.slice(0, 63), endpoint.token + "0", undefined]) {
      const client = await RawClient.open(endpoint.port);
      client.sendJson({ type: "hello", token, protocol: 1 });
      await client.closed;
      expect(client.messages).toMatchObject([{ type: "hello_error", code: "unauthorized" }]);
    }
  });

  it("reports protocol_mismatch for another protocol number", async () => {
    const client = await RawClient.open(endpoint.port);
    client.sendJson({ type: "hello", token: endpoint.token, client: "t", client_version: "0", protocol: 2 });
    const closed = await client.closed;
    expect(client.messages).toMatchObject([{ type: "hello_error", code: "protocol_mismatch" }]);
    expect(closed.code).toBe(4002);
  });

  it("closes a connection that sends a request before hello, without answering it", async () => {
    const client = await RawClient.open(endpoint.port);
    client.sendJson({ id: 1, method: "get_project_info", params: {} });
    await client.closed;
    expect(client.messages).toMatchObject([{ type: "hello_error", code: "unauthorized" }]);
    expect(client.messages.some((m) => (m as { id?: unknown }).id === 1)).toBe(false);
  });

  it("closes a silent connection after about 3 seconds", async () => {
    const client = await RawClient.open(endpoint.port);
    const closed = await client.closed;
    expect(closed.atMs).toBeGreaterThanOrEqual(2_800);
    expect(closed.atMs).toBeLessThan(3_000 + slowLimit(1_500));
    expect(client.messages).toMatchObject([{ type: "hello_error", code: "unauthorized" }]);
  });

  it("does not expose request headers, so an Origin header cannot be refused (the token is the control)", async () => {
    // Godot 4.7 has no API to read the upgrade request headers of an accepted
    // WebSocketPeer. A browser-like connection without the token still fails.
    const client = await RawClient.open(endpoint.port, { Origin: "https://example.com" });
    client.sendJson({ type: "hello", token: "0".repeat(64), protocol: 1 });
    await client.closed;
    expect(client.messages).toMatchObject([{ type: "hello_error", code: "unauthorized" }]);
  });
});

describe("request errors", () => {
  let client: RawClient;

  beforeAll(async () => {
    client = await RawClient.authenticated(endpoint.port, endpoint.token);
  });

  afterAll(() => client?.close());

  it("answers an unknown method with unknown_method", async () => {
    const reply = await client.request(10, "no_such_method");
    expect(reply).toMatchObject({ id: 10, ok: false, error: { code: "unknown_method" } });
  });

  it("answers malformed JSON with id null and keeps the connection", async () => {
    client.sendText("{this is not json");
    const reply = await client.waitFor((m) => (m as { id?: unknown }).id === null);
    expect(reply).toMatchObject({ id: null, ok: false, error: { code: "invalid_params" } });
    expect(String((reply.error as { message: string }).message)).toContain("Malformed JSON");
    client.messages.length = 0;
    expect(await client.request(11, "internal.echo", { value: 1 })).toMatchObject({ id: 11, ok: true });
  });

  it("answers a frame without id with id null, and one without method with its id", async () => {
    client.messages.length = 0;
    client.sendJson({ method: "internal.echo", params: { value: 1 } });
    expect(await client.waitFor((m) => (m as { id?: unknown }).id === null)).toMatchObject({
      ok: false,
      error: { code: "invalid_params" },
    });
    expect(await client.request(12, "")).toMatchObject({ id: 12, ok: false, error: { code: "invalid_params" } });
    client.sendJson({ id: 13 });
    expect(await client.waitFor((m) => (m as { id?: unknown }).id === 13)).toMatchObject({ ok: false, error: { code: "invalid_params" } });
    client.sendJson([1, 2, 3]);
    client.sendJson({ id: 14, method: "internal.echo", params: [1] });
    expect(await client.waitFor((m) => (m as { id?: unknown }).id === 14)).toMatchObject({ ok: false, error: { code: "invalid_params" } });
    expect(await client.request(15, "internal.echo", { value: "still fine" })).toMatchObject({ ok: true });
  });

  it("accepts string ids", async () => {
    expect(await client.request("abc", "internal.echo", { value: 2 })).toMatchObject({ id: "abc", ok: true, result: { value: 2 } });
  });

  for (const mode of ["error", "bad_return", "script_error"]) {
    it(`internal.fail ${mode} returns internal and the connection keeps working`, async () => {
      const id = `fail-${mode}`;
      const reply = await client.request(id, "internal.fail", { mode });
      expect(reply).toMatchObject({ id, ok: false, error: { code: "internal" } });
      expect(await client.request(`after-${mode}`, "internal.echo", { value: mode })).toMatchObject({
        ok: true,
        result: { value: mode },
      });
    });
  }

  it("records the provoked script error in the log buffer with file, line and function", async () => {
    const entries = await fetchLogs(endpoint);
    const scriptError = entries.find((e) => e.kind === "error" && e.text.includes("Cannot call method 'call' on a null value"));
    expect(scriptError).toMatchObject({
      file: "res://addons/godot_mcp_max/commands/internal_commands.gd",
      function: "fail",
    });
    expect(scriptError?.line).toBeGreaterThan(0);
    expect(entries.some((e) => e.kind === "message" && e.text.startsWith("[godot-mcp-max] Listening"))).toBe(true);
    const seqs = entries.map((e) => e.seq);
    expect(seqs).toEqual([...seqs].sort((a, b) => a - b));
    const latest = seqs[seqs.length - 1] as number;
    expect(await fetchLogs(endpoint, latest)).toEqual([]);
  });
});
