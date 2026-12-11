import { describe, expect, it } from "vitest";
import { isGodotCommand, processesInProject } from "../helpers/pid-registry.js";

describe("test process sweep", () => {
  it("counts only Godot executables, never other programs that name the project", () => {
    expect(isGodotCommand("godot --headless --editor --path /tmp/godot-mcp-max-test-abc")).toBe(true);
    expect(isGodotCommand("/Applications/Godot.app/Contents/MacOS/Godot --path /tmp/godot-mcp-max-test-abc -e res://main.tscn")).toBe(true);
    expect(isGodotCommand("/Applications/Godot 4.app/Contents/MacOS/Godot --headless")).toBe(true);
    expect(isGodotCommand("C:\\Godot\\Godot_v4.7-stable_win64.exe --path C:\\tmp\\godot-mcp-max-test-abc")).toBe(true);
    expect(isGodotCommand("/usr/bin/node /repo/godot-mcp-max/server/dist/index.js --project /tmp/godot-mcp-max-test-abc")).toBe(false);
    expect(isGodotCommand("bash -c ls /tmp/godot-mcp-max-test-abc")).toBe(false);
  });

  it("finds processes of a temp project by path, only for the run's temp folders", () => {
    const dir = "/tmp/godot-mcp-max-test-abc";
    const list = [
      { pid: 11, command: `godot --headless --editor --path ${dir} --lsp-port 6100` },
      { pid: 12, command: `/Applications/Godot.app/Contents/MacOS/Godot --path ${dir} -e res://main.tscn` },
      { pid: 13, command: `/usr/bin/node /repo/server/dist/index.js --project ${dir}` },
      { pid: 14, command: `godot --headless --editor --path ${dir}x` },
      { pid: 15, command: "godot --headless --editor --path /home/me/game" },
    ];
    expect(processesInProject(dir, list)).toEqual([11, 12]);
    expect(processesInProject("/home/me/game", list)).toEqual([]);
  });
});
