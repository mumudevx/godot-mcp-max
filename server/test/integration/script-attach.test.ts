import fs from "node:fs";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { dump, editCycle, node, nodeBlock, NODE_ERRORS, rejected, type EditFields } from "../helpers/node-tools.js";
import type { ToolSession } from "../helpers/project-tools.js";
import { fixture, startScriptSession, writeText } from "../helpers/script-tools.js";

interface AttachResult extends EditFields {
  path: string;
  script: string | null;
  previous_script: string | null;
  unchanged?: boolean;
}

/** Copies of holder.tscn, one per editing test, so each starts pristine. */
const COPIES = ["attach_new", "detach", "replace", "attach_class", "attach_tool", "refusals"];
const copy = (name: string): string => fixture(`${name}.tscn`);

describe("attach_script", () => {
  let session: ToolSession;

  beforeAll(async () => {
    session = await startScriptSession({
      mutate: (dir) => {
        const text = fs.readFileSync(path.join(dir, "script_fixture", "holder.tscn"), "utf8").replace(/^(\[gd_scene[^\]]*?) uid="[^"]+"/, "$1");
        for (const name of COPIES) fs.writeFileSync(path.join(dir, "script_fixture", `${name}.tscn`), text);
        fs.writeFileSync(
          path.join(dir, "script_fixture", "other_mover.gd"),
          "extends Node2D\n## Second Node2D script for attach_script.\n\n@export var speed: int = 1\n@export var label: String = \"other\"\n",
        );
      },
    });
  });

  afterAll(async () => {
    await session?.stop(NODE_ERRORS);
  });

  it("attaches a script to a node without one", async () => {
    await editCycle<AttachResult>(session, {
      scene: copy("attach_new"),
      call: () => session.ok<AttachResult>("attach_script", { path: "Body", script: fixture("mover.gd") }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: "Body", script: fixture("mover.gd"), previous_script: null });
        expect(result.undo_action).toMatch(/mover\.gd/);
        expect(node(after, "Body").properties.script).toEqual({ $file: fixture("mover.gd") });
        expect(node(after, "Body").properties.speed).toBe(3);
      },
      disk: (text) => {
        expect(nodeBlock(text, "Body", ".")).toMatch(/script = ExtResource\("[^"]+"\)/);
      },
      fresh: (fresh) => {
        expect(node(fresh, "Body").properties.script).toEqual({ $file: fixture("mover.gd") });
      },
    });
  });

  it("detaches a script, and undo brings back the script and its values", async () => {
    await editCycle<AttachResult>(session, {
      scene: copy("detach"),
      call: () => session.ok<AttachResult>("attach_script", { path: "Moving", script: null }),
      live: (result, after, before) => {
        expect(result).toMatchObject({ path: "Moving", script: null, previous_script: fixture("mover.gd") });
        expect(node(before, "Moving").properties.speed).toBe(9);
        expect(node(after, "Moving").properties.script).toBe(null);
        expect(node(after, "Moving").properties).not.toHaveProperty("speed");
      },
      disk: (text) => {
        const block = nodeBlock(text, "Moving", ".");
        expect(block).not.toMatch(/script =/);
        expect(block).not.toMatch(/speed/);
      },
    });
  });

  it("replaces a script; undo restores the old script with its values", async () => {
    await editCycle<AttachResult>(session, {
      scene: copy("replace"),
      call: () => session.ok<AttachResult>("attach_script", { path: "Moving", script: fixture("other_mover.gd") }),
      live: (result, after) => {
        expect(result).toMatchObject({ script: fixture("other_mover.gd"), previous_script: fixture("mover.gd") });
        expect(node(after, "Moving").properties.label).toBe("other");
      },
      disk: (text) => {
        expect(nodeBlock(text, "Moving", ".")).not.toMatch(/label/);
      },
    });
  });

  it("attaches a class_name script given by uid-less path relative to res://", async () => {
    await editCycle<AttachResult>(session, {
      scene: copy("attach_class"),
      call: () => session.ok<AttachResult>("attach_script", { path: ".", script: "script_fixture/helper.gd" }),
      live: (result, after) => {
        expect(result).toMatchObject({ path: ".", script: fixture("helper.gd") });
        expect(node(after, ".").properties.power).toBe(3);
      },
      restart: false,
    });
  });

  it("attaches a @tool script, which runs in the editor at once", async () => {
    await editCycle<AttachResult>(session, {
      scene: copy("attach_tool"),
      call: () => session.ok<AttachResult>("attach_script", { path: "Body", script: fixture("live_tool.gd") }),
      live: async () => {
        const state = await session.ok<{ nodes: Array<{ path: string; call_result?: string }> }>("internal.script_state", { path: fixture("live_tool.gd"), call: "answer" });
        expect(state.nodes).toEqual([{ path: "Body", call_result: "1" }]);
      },
      restart: false,
    });
  });

  it("changes nothing when the node already has that script or none to detach", async () => {
    await session.ok("open_scene", { path: copy("refusals") });
    const before = await dump(session);
    expect(await session.ok("attach_script", { path: "Moving", script: fixture("mover.gd") })).toMatchObject({ unchanged: true, script: fixture("mover.gd"), previous_script: fixture("mover.gd"), undo_action: null });
    expect(await session.ok("attach_script", { path: "Body", script: null })).toMatchObject({ unchanged: true, script: null, previous_script: null, undo_action: null });
    const after = await dump(session);
    expect(after.history).toEqual(before.history);
    expect(after.nodes).toEqual(before.nodes);
  });

  it("refuses scripts that do not fit or do not compile, and bad input", async () => {
    await session.ok("open_scene", { path: copy("refusals") });
    const fit = await rejected(session, "attach_script", { path: "Label", script: fixture("mover.gd") }, "invalid_params");
    expect(fit.message).toContain("Node2D");
    expect(fit.message).toContain("Label");
    const sprite = await rejected(session, "attach_script", { path: "Body", script: fixture("sprite_only.gd") }, "invalid_params");
    expect(sprite.message).toContain("Sprite2D");

    writeText(session, "res://attach/broken.gd", "extends Node2D\nvar speed: int = \n");
    const broken = await rejected(session, "attach_script", { path: "Body", script: "res://attach/broken.gd" }, "invalid_params");
    expect(broken.data).toMatchObject({ errors: [expect.objectContaining({ line: 2 })] });

    const missing = await rejected(session, "attach_script", { path: "Body", script: "res://script_fixture/movr.gd" }, "not_found");
    expect(JSON.stringify(missing)).toContain("mover.gd");
    await rejected(session, "attach_script", { path: "Body", script: "res://x.cs" }, "invalid_params");
    await rejected(session, "attach_script", { path: "Body", script: fixture("holder.tscn") }, "invalid_params");
    await rejected(session, "attach_script", { path: "Nope", script: fixture("mover.gd") }, "not_found");
    await rejected(session, "attach_script", { path: "Body" }, "invalid_params");
    await rejected(session, "attach_script", { path: "Body", script: 5 }, "invalid_params");
    await rejected(session, "attach_script", { path: "Body", script: "" }, "invalid_params");
  });
});
