import { afterAll, describe, expect, it } from "vitest";
import { EditorClient } from "../../src/bridge/editor-client.js";
import { GodotError } from "../../src/bridge/errors.js";
import { expectNoUnexpectedErrors } from "../helpers/editor-logs.js";
import { assertNoEditorsLeft, createTestProject, removeTestProject, startEditor, type GodotEditor } from "../helpers/godot.js";

const editors: GodotEditor[] = [];
let project: string | undefined;

afterAll(async () => {
  for (const editor of editors) await editor.stop();
  if (project) removeTestProject(project);
  assertNoEditorsLeft();
});

async function rejection(promise: Promise<unknown>): Promise<GodotError> {
  try {
    await promise;
  } catch (err) {
    expect(err).toBeInstanceOf(GodotError);
    return err as GodotError;
  }
  throw new Error("expected a rejection");
}

describe("editor restart", () => {
  it("rejects promptly when the editor dies mid-request, then works with a new editor on the same project", async () => {
    project = await createTestProject();
    const first = await startEditor({ projectDir: project });
    editors.push(first);
    const client = new EditorClient({ locateProject: () => project as string });
    try {
      const before = await client.connect();
      expect(before.project_path).toBe(project);

      const pending = rejection(client.call("internal.sleep", { seconds: 30 }));
      await new Promise((r) => setTimeout(r, 300));
      expect(client.pendingCount).toBe(1);
      const killedAt = Date.now();
      await first.crash();
      const err = await pending;
      expect(Date.now() - killedAt).toBeLessThan(2_000);
      expect(err.code).toBe("disconnected");
      expect(client.connected).toBe(false);

      // The endpoint file is now stale (a crash cannot remove it).
      const stale = await rejection(client.call("get_project_info"));
      expect(stale.code).toBe("connection_refused");

      const second = await startEditor({ projectDir: project });
      editors.push(second);
      expect(second.endpoint?.token).not.toBe(first.endpoint?.token);
      const info = await client.call<{ project_path: string }>("get_project_info");
      expect(info.project_path).toBe(project);
      expect(client.connected).toBe(true);
      await expectNoUnexpectedErrors(second.endpoint!);
    } finally {
      client.close();
    }
  });
});
