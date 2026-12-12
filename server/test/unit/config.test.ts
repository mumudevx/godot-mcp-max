import { describe, expect, it } from "vitest";
import { ConfigError, parseArgs } from "../../src/config.js";

describe("parseArgs", () => {
  it("defaults to the minimal profile, stable only, 30 s timeout", () => {
    const parsed = parseArgs([], {}, "/tmp");
    expect(parsed.kind).toBe("run");
    if (parsed.kind !== "run") return;
    expect(parsed.config.profile).toBe("minimal");
    expect(parsed.config.toolsets).toEqual(["core", "scene", "script", "editor"]);
    expect(parsed.config.includeWip).toBe(false);
    expect(parsed.config.requestTimeoutMs).toBe(30_000);
    expect(parsed.config.projectArg).toBeUndefined();
  });

  it("reads --project and --toolsets in both spellings", () => {
    const a = parseArgs(["--project", "/p", "--toolsets", "core, scene"], {}, "/tmp");
    const b = parseArgs(["--project=/p", "--toolsets=core,scene"], {}, "/tmp");
    for (const parsed of [a, b]) {
      if (parsed.kind !== "run") throw new Error("expected run");
      expect(parsed.config.projectArg).toBe("/p");
      expect(parsed.config.toolsets).toEqual(["core", "scene"]);
    }
  });

  it("reads toolsets and the wip flag from the environment; --toolsets wins", () => {
    const parsed = parseArgs([], { GODOT_MCP_MAX_TOOLSETS: "core", GODOT_MCP_MAX_INCLUDE_WIP: "1" }, "/tmp");
    if (parsed.kind !== "run") throw new Error("expected run");
    expect(parsed.config.toolsets).toEqual(["core"]);
    expect(parsed.config.includeWip).toBe(true);
    const overridden = parseArgs(["--toolsets", "scene"], { GODOT_MCP_MAX_TOOLSETS: "core" }, "/tmp");
    if (overridden.kind !== "run") throw new Error("expected run");
    expect(overridden.config.toolsets).toEqual(["scene"]);
  });

  it("rejects unknown arguments and missing values", () => {
    expect(() => parseArgs(["--nope"], {}, "/tmp")).toThrow(ConfigError);
    expect(() => parseArgs(["--project"], {}, "/tmp")).toThrow(ConfigError);
    expect(() => parseArgs([], { GODOT_MCP_MAX_TIMEOUT_MS: "-1" }, "/tmp")).toThrow(ConfigError);
  });

  it("recognises --help and --version", () => {
    expect(parseArgs(["--help"], {}, "/tmp").kind).toBe("help");
    expect(parseArgs(["--version"], {}, "/tmp").kind).toBe("version");
  });
});
