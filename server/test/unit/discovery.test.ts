import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { endpointPath, findProject, readEndpoint } from "../../src/bridge/discovery.js";
import { GodotError } from "../../src/bridge/errors.js";

let root: string;
let projectA: string;
let projectB: string;

function makeProject(dir: string): string {
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "project.godot"), "config_version=5\n");
  return dir;
}

function codeOf(fn: () => unknown): string {
  try {
    fn();
  } catch (err) {
    expect(err).toBeInstanceOf(GodotError);
    return (err as GodotError).code;
  }
  throw new Error("expected an error");
}

beforeEach(() => {
  root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-unit-")));
  projectA = makeProject(path.join(root, "a"));
  projectB = makeProject(path.join(root, "b"));
});

afterEach(() => {
  fs.rmSync(root, { recursive: true, force: true });
});

describe("findProject", () => {
  it("uses --project first", () => {
    expect(findProject({ projectArg: projectA, env: { GODOT_PROJECT: projectB }, cwd: projectB })).toBe(projectA);
  });

  it("resolves a relative --project against the working directory", () => {
    expect(findProject({ projectArg: "a", env: {}, cwd: root })).toBe(projectA);
  });

  it("uses GODOT_PROJECT when there is no --project", () => {
    expect(findProject({ env: { GODOT_PROJECT: projectB }, cwd: projectA })).toBe(projectB);
  });

  it("walks up from the working directory", () => {
    const deep = path.join(projectA, "scenes", "levels", "one");
    fs.mkdirSync(deep, { recursive: true });
    expect(findProject({ env: {}, cwd: deep })).toBe(projectA);
  });

  it("accepts the path to project.godot itself", () => {
    expect(findProject({ projectArg: path.join(projectA, "project.godot"), env: {}, cwd: root })).toBe(projectA);
    expect(findProject({ env: { GODOT_PROJECT: path.join(projectB, "project.godot") }, cwd: root })).toBe(projectB);
  });

  it("reports project_not_found when nothing matches", () => {
    const empty = path.join(root, "empty");
    fs.mkdirSync(empty);
    // root has no project.godot and neither do its parents in the temp folder.
    expect(codeOf(() => findProject({ env: {}, cwd: empty }))).toBe("project_not_found");
  });

  it("reports project_not_found for an explicit path that is not a project, without falling through", () => {
    const empty = path.join(root, "empty");
    fs.mkdirSync(empty);
    expect(codeOf(() => findProject({ projectArg: empty, env: {}, cwd: projectA }))).toBe("project_not_found");
    expect(codeOf(() => findProject({ env: { GODOT_PROJECT: path.join(root, "missing") }, cwd: projectA }))).toBe(
      "project_not_found",
    );
  });
});

describe("readEndpoint", () => {
  it("reports endpoint_missing when the file does not exist", () => {
    expect(codeOf(() => readEndpoint(projectA))).toBe("endpoint_missing");
  });

  it("reports endpoint_invalid for broken JSON or missing fields", () => {
    fs.mkdirSync(path.dirname(endpointPath(projectA)), { recursive: true });
    fs.writeFileSync(endpointPath(projectA), "{not json");
    expect(codeOf(() => readEndpoint(projectA))).toBe("endpoint_invalid");
    fs.writeFileSync(endpointPath(projectA), JSON.stringify({ port: 0, token: "" }));
    expect(codeOf(() => readEndpoint(projectA))).toBe("endpoint_invalid");
  });

  it("reads a valid file fresh every time", () => {
    fs.mkdirSync(path.dirname(endpointPath(projectA)), { recursive: true });
    const write = (port: number): void =>
      fs.writeFileSync(endpointPath(projectA), JSON.stringify({ port, pid: 1, token: "abc", protocol: 1 }));
    write(6570);
    expect(readEndpoint(projectA).port).toBe(6570);
    write(6571);
    expect(readEndpoint(projectA).port).toBe(6571);
  });
});
