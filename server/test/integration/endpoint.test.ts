import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { endpointPath } from "../../src/bridge/discovery.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, removeTestProject, runGodot, startEditor, type GodotEditor } from "../helpers/godot.js";
import { RawClient } from "../helpers/raw-client.js";

describe("endpoint file", () => {
  let editor: GodotEditor;

  beforeAll(async () => {
    editor = await startEditor();
  });

  afterAll(async () => {
    if (editor?.endpoint && editor.running) await expectNoUnexpectedErrors(editor.endpoint);
    await editor?.stop();
    assertNoEditorsLeft();
  });

  it("exists with every field, and the token is 64 hex characters", () => {
    const raw = JSON.parse(fs.readFileSync(endpointPath(editor.projectDir), "utf8")) as Record<string, unknown>;
    expect(Object.keys(raw).sort()).toEqual(
      ["executable", "godot_version", "pid", "plugin_version", "port", "project_path", "protocol", "token"].sort(),
    );
    // The editor's own executable, for the headless tools (M8).
    expect(fs.statSync(raw.executable as string).isFile()).toBe(true);
    expect(raw.port).toBeGreaterThanOrEqual(6570);
    expect(raw.port).toBeLessThanOrEqual(6589);
    expect(raw.pid).toBe(editor.pid);
    expect(raw.token).toMatch(/^[0-9a-f]{64}$/);
    expect(raw.project_path).toBe(editor.projectDir);
    expect(raw.godot_version).toMatch(/^\d+\.\d+\.\d+-[a-z0-9]+$/);
    expect(raw.plugin_version).toBe("0.1.0");
    expect(raw.protocol).toBe(1);
  });

  it.skipIf(process.platform === "win32")("is readable by its owner only (0600), inside a 0700 folder", () => {
    const file = endpointPath(editor.projectDir);
    expect(fs.statSync(file).mode & 0o777).toBe(0o600);
    expect(fs.statSync(path.dirname(file)).mode & 0o777).toBe(0o700);
    // The atomic write leaves no temp file behind.
    expect(fs.readdirSync(path.dirname(file))).toEqual(["endpoint.json"]);
  });

  it("listens on 127.0.0.1 only", async () => {
    const external = Object.values(os.networkInterfaces())
      .flat()
      .find((i) => i && i.family === "IPv4" && !i.internal);
    const port = editor.endpoint?.port as number;
    const loopback = await canConnect("127.0.0.1", port);
    expect(loopback).toBe(true);
    if (!external) {
      console.warn("no non-loopback IPv4 interface; only the loopback half of this check ran");
      return;
    }
    expect(await canConnect(external.address, port)).toBe(false);
  });
});

describe("plugin lifecycle", () => {
  it("removes the endpoint file after a clean quit, and uses a new token on every start", async () => {
    const project = await createTestProject();
    try {
      const first = await startEditor({ projectDir: project });
      const firstToken = first.endpoint?.token;
      const client = await RawClient.authenticated(first.endpoint!.port, firstToken!);
      const reply = await client.request(1, "internal.quit");
      expect(reply).toMatchObject({ id: 1, ok: true });
      const code = await first.exited;
      expect(code).toBe(0);
      expect(fs.existsSync(endpointPath(project))).toBe(false);
      expect(first.output).toContain("[godot-mcp-max] Stopping.");

      const second = await startEditor({ projectDir: project });
      expect(second.endpoint?.token).toMatch(/^[0-9a-f]{64}$/);
      expect(second.endpoint?.token).not.toBe(firstToken);
      await second.stop();
    } finally {
      removeTestProject(project);
    }
  });

  it("does nothing during an --import run", async () => {
    const project = await createTestProject();
    try {
      const result = await runGodot(["--headless", "--path", project, "--import"], { projectDir: project });
      expect(result.code).toBe(0);
      expect(result.output).not.toContain("[godot-mcp-max]");
      expect(fs.existsSync(path.join(project, ".godot", "mcp_max"))).toBe(false);
    } finally {
      removeTestProject(project);
    }
  });

  it("uses a fixed port from godot_mcp_max/port, and reports a busy fixed port as an error", async () => {
    const free = await freePort();
    const fixed = await startEditor({ projectDir: await createTestProject({ mutate: (dir) => setPort(dir, free) }) });
    try {
      expect(fixed.endpoint?.port).toBe(free);
    } finally {
      await fixed.stop();
      removeTestProject(fixed.projectDir);
    }

    const blocker = net.createServer();
    await new Promise<void>((resolve) => blocker.listen(0, "127.0.0.1", () => resolve()));
    const busy = (blocker.address() as net.AddressInfo).port;
    const project = await createTestProject({ mutate: (dir) => setPort(dir, busy) });
    const editor = await startEditor({ projectDir: project, waitForEndpoint: false });
    try {
      await editor.waitForOutput(`Cannot listen on 127.0.0.1:${busy}`);
      expect(editor.output).toContain("ERROR:");
      expect(editor.output).not.toContain("[godot-mcp-max] Listening");
      expect(fs.existsSync(endpointPath(project))).toBe(false);
    } finally {
      await editor.stop();
      removeTestProject(project);
      blocker.close();
    }
  });
});

function setPort(dir: string, port: number): void {
  const file = path.join(dir, "project.godot");
  fs.appendFileSync(file, `\n[godot_mcp_max]\n\nport=${port}\n`);
}

async function freePort(): Promise<number> {
  const server = net.createServer();
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
  const port = (server.address() as net.AddressInfo).port;
  await new Promise<void>((resolve) => server.close(() => resolve()));
  return port;
}

function canConnect(host: string, port: number): Promise<boolean> {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port, timeout: 1_000 });
    socket.once("connect", () => {
      socket.destroy();
      resolve(true);
    });
    socket.once("error", () => resolve(false));
    socket.once("timeout", () => {
      socket.destroy();
      resolve(false);
    });
  });
}
